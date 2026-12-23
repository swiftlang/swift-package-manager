//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import _Concurrency

public import struct Basics.AbsolutePath
public import struct Basics.InternalError
public import class Basics.ObservabilityScope
public import func Basics.os_signpost
public import struct Basics.RelativePath
public import enum Basics.SignpostName
public import struct Basics.SourceControlURL
public import class Basics.ThreadSafeKeyValueStore
import class Dispatch.DispatchGroup
import struct Dispatch.DispatchTime
import enum Dispatch.DispatchTimeInterval
public import struct PackageGraph.Assignment
public import enum PackageGraph.BoundVersion
public import enum PackageGraph.ContainerUpdateStrategy
public import protocol PackageGraph.CustomPackageContainer
public import protocol PackageGraph.PackageContainer
public import struct PackageGraph.DependencyResolverBinding
public import protocol PackageGraph.DependencyResolverDelegate
public import struct PackageGraph.Incompatibility
public import struct PackageGraph.MultiplexResolverDelegate
public import struct PackageGraph.ObservabilityDependencyResolverDelegate
public import struct PackageGraph.PackageContainerConstraint
public import protocol PackageGraph.PackageContainerProvider
public import struct PackageGraph.PackageGraphRoot
public import struct PackageGraph.PackageGraphRootInput
public import class PackageGraph.ResolvedPackagesStore
public import struct PackageGraph.PubGrubDependencyResolver
public import struct PackageGraph.Term
import class PackageLoading.ManifestLoader
public import enum PackageModel.PackageDependency
public import struct PackageModel.PackageIdentity
public import struct PackageModel.PackageReference
public import enum PackageModel.ProductFilter
public import struct PackageModel.ToolsVersion
public import struct SourceControl.Revision
public import enum TSCUtility.Diagnostics
public import struct TSCUtility.Version
public import struct PackageModel.TargetDescription
public import struct PackageModel.TraitDescription
public import enum PackageModel.TraitConfiguration
public import class PackageModel.Manifest
public import enum PackageModel.MultiMajorVersions

extension Workspace {
    enum ResolvedFileStrategy {
        case lockFile
        case update(forceResolution: Bool)
        case bestEffort
    }

    func _updateDependencies(
        root: PackageGraphRootInput,
        packages: [String] = [],
        dryRun: Bool = false,
        observabilityScope: ObservabilityScope
    ) async throws -> [(PackageReference, Workspace.PackageStateChange)]? {
        let start = DispatchTime.now()
        self.delegate?.willUpdateDependencies()
        defer {
            self.delegate?.didUpdateDependencies(duration: start.distance(to: .now()))
        }

        // Create cache directories.
        self.createCacheDirectories(observabilityScope: observabilityScope)

        // Load the root manifests and currently checked out manifests.
        let rootManifests = try await self.loadRootManifests(
            packages: root.packages,
            observabilityScope: observabilityScope
        )
        let rootManifestsMinimumToolsVersion = rootManifests.values.map(\.toolsVersion).min() ?? ToolsVersion.current
        let resolvedFileOriginHash = try self.computeResolvedFileOriginHash(root: root)

        // Load the current manifests.
        let graphRoot = try PackageGraphRoot(
            input: root,
            manifests: rootManifests,
            dependencyMapper: self.dependencyMapper,
            observabilityScope: observabilityScope,
            enabledTraitsMap: self.enabledTraitsMap
        )
        let currentManifests = try await self.loadDependencyManifests(
            root: graphRoot,
            observabilityScope: observabilityScope
        )

        // Abort if we're unable to load the `Package.resolved` store or have any diagnostics.
        guard let resolvedPackagesStore = observabilityScope.trap({
            try self.resolvedPackagesStore.load()
        }) else {
            return nil
        }

        // Ensure we don't have any error at this point.
        guard !observabilityScope.errorsReported else {
            return nil
        }

        // Add unversioned constraints for edited packages.
        var updateConstraints = currentManifests.editedPackagesConstraints

        // Create constraints based on root manifest and `Package.resolved` for the update resolution.
        updateConstraints += try graphRoot.constraints(self.enabledTraitsMap)

        let resolvedPackages: ResolvedPackagesStore.ResolvedPackages
        let skipUpdateForResolvedPackages = !packages.isEmpty
        if packages.isEmpty {
            // No input packages so we have to do a full update. Set resolved packages map to empty.
            resolvedPackages = [:]
        } else {
            // We have input packages so we have to partially update the package graph. Remove
            // resolved packages for the input packages so only those packages are updated.
            resolvedPackages = resolvedPackagesStore.resolvedPackages
                .filter {
                    !packages.contains($0.value.packageRef.identity.description) && !packages
                        .contains($0.value.packageRef.deprecatedName)
                }
        }

        let updateResults: PubGrubDependencyResolver.ResolutionResult
        if skipUpdateForResolvedPackages && !self.configuration.skipDependenciesUpdates {
            guard let result = try await self.solveKeepingResolvedPackages(
                graphRoot: graphRoot,
                dependencyManifests: currentManifests,
                resolvedPackages: resolvedPackages,
                constraints: updateConstraints,
                observabilityScope: observabilityScope
            ) else {
                return nil
            }
            switch result {
            case .success(let bindings):
                updateResults = bindings
            case .failure(let error):
                observabilityScope.emit(error)
                return nil
            }
        } else {
            // Resolve the dependencies.
            let (packagesToWarm, prefetchedContainers) = await self.prefetchContainers(
                rootManifests: rootManifests,
                rootDependencies: root.dependencies,
                observabilityScope: observabilityScope
            )
            let resolver = try self.createResolver(
                resolvedPackages: resolvedPackages,
                prefetchPackages: packagesToWarm,
                prefetchedContainers: prefetchedContainers,
                observabilityScope: observabilityScope
            )
            self.activeResolver = resolver

            updateResults = await self.resolveDependencies(
                resolver: resolver,
                constraints: updateConstraints,
                observabilityScope: observabilityScope
            )

            // Reset the active resolver.
            self.activeResolver = nil
        }

        guard !observabilityScope.errorsReported else {
            return nil
        }

        if dryRun {
            return await observabilityScope.trap {
                try await self.computePackageStateChanges(
                    root: graphRoot,
                    resolvedDependencies: updateResults,
                    updateBranches: true,
                    observabilityScope: observabilityScope
                )
            }
        }

        // Update the checkouts based on new dependency resolution.
        let packageStateChanges = await self.updateDependenciesCheckouts(
            root: graphRoot,
            updateResults: updateResults,
            updateBranches: true,
            observabilityScope: observabilityScope
        )
        guard !observabilityScope.errorsReported else {
            return nil
        }

        // Reset traits map so updated manifests (potentially new versions with different traits)
        // rebuild it from scratch rather than accumulating stale entries from previous versions.
        self.enabledTraitsMap = .init()

        // Load the updated manifests.
        let updatedDependencyManifests = try await self.loadDependencyManifests(
            root: graphRoot,
            observabilityScope: observabilityScope
        )
        // If we have missing packages, something is fundamentally wrong with the resolution of the graph
        let possibleMissingPackages = try updatedDependencyManifests.missingPackages
        var stillMissingPackages: [PackageReference] = []
        for pkg in possibleMissingPackages {
            if await !self.state.isMultiMajor(identity: pkg.identity) {
                stillMissingPackages.append(pkg)
            }
        }
        guard stillMissingPackages.isEmpty else {
            observabilityScope.emit(BinaryArtifactsManagerError.exhaustedAttempts(missing: stillMissingPackages))
            return nil
        }

        // Update the resolved file.
        try await self.saveResolvedFile(
            resolvedPackagesStore: resolvedPackagesStore,
            dependencyManifests: updatedDependencyManifests,
            originHash: resolvedFileOriginHash,
            rootManifestsMinimumToolsVersion: rootManifestsMinimumToolsVersion,
            observabilityScope: observabilityScope
        )

        // Update the binary target artifacts.
        let addedOrUpdatedPackages = packageStateChanges.compactMap { $0.1.isAddedOrUpdated ? $0.0 : nil }
        try await self.updateBinaryArtifacts(
            manifests: updatedDependencyManifests,
            addedOrUpdatedPackages: addedOrUpdatedPackages,
            observabilityScope: observabilityScope
        )

        // Update prebuilts
        try await self.updatePrebuilts(
            manifests: currentManifests,
            addedOrUpdatedPackages: addedOrUpdatedPackages,
            observabilityScope: observabilityScope
        )

        // Update traits; validation check.
        try await self.validateUpdatedTraits(
            manifests: updatedDependencyManifests,
            addedOrUpdatedPackages: addedOrUpdatedPackages,
            observabilityScope: observabilityScope
        )

        return packageStateChanges
    }

    @discardableResult
    func _resolve(
        root: PackageGraphRootInput,
        explicitProduct: String?,
        resolvedFileStrategy: ResolvedFileStrategy,
        observabilityScope: ObservabilityScope
    ) async throws -> DependencyManifests {
        let start = DispatchTime.now()
        self.delegate?.willResolveDependencies()
        defer {
            self.delegate?.didResolveDependencies(duration: start.distance(to: .now()))
        }

        switch resolvedFileStrategy {
        case .lockFile:
            observabilityScope.emit(info: "using '\(self.location.resolvedVersionsFile.basename)' file as lock file")
            return try await self._resolveBasedOnResolvedVersionsFile(
                root: root,
                explicitProduct: explicitProduct,
                observabilityScope: observabilityScope
            )
        case .update(let forceResolution):
            return try await resolveAndUpdateResolvedFile(forceResolution: forceResolution)
        case .bestEffort:
            guard await !self.state.dependencies.hasEditedDependencies() else {
                return try await resolveAndUpdateResolvedFile(forceResolution: false)
            }
            guard self.fileSystem.exists(self.location.resolvedVersionsFile) else {
                return try await resolveAndUpdateResolvedFile(forceResolution: false)
            }

            guard let resolvedPackagesStore = try? self.resolvedPackagesStore.load(), let storedHash = resolvedPackagesStore.originHash else {
                observabilityScope
                    .emit(
                        debug: "'\(self.location.resolvedVersionsFile.basename)' origin hash is missing. resolving and updating accordingly"
                    )
                return try await resolveAndUpdateResolvedFile(forceResolution: false)
            }

            let currentHash = try self.computeResolvedFileOriginHash(root: root)
            guard storedHash == currentHash else {
                observabilityScope
                    .emit(
                        debug: "'\(self.location.resolvedVersionsFile.basename)' origin hash does do not match manifest dependencies. resolving and updating accordingly"
                    )
                return try await resolveAndUpdateResolvedFile(forceResolution: false)
            }

            observabilityScope
                .emit(
                    debug: "'\(self.location.resolvedVersionsFile.basename)' origin hash matches manifest dependencies, attempting resolution based on this file"
                )
            let (manifests, precomputationResult) = try await self.tryResolveBasedOnResolvedVersionsFile(
                root: root,
                explicitProduct: explicitProduct,
                observabilityScope: observabilityScope
            )
            switch precomputationResult {
            case .notRequired:
                return manifests
            case .required(reason: .errorsPreviouslyReported):
                return manifests
            case .required(let reason):
                // FIXME: ideally this is not done based on a side-effect
                let reasonString = Self.format(workspaceResolveReason: reason)
                observabilityScope
                    .emit(
                        debug: "resolution based on '\(self.location.resolvedVersionsFile.basename)' could not be completed because \(reasonString). resolving and updating accordingly"
                    )
                return try await resolveAndUpdateResolvedFile(forceResolution: false)
            }
        }

        func resolveAndUpdateResolvedFile(forceResolution: Bool) async throws -> DependencyManifests {
            observabilityScope.emit(debug: "resolving and updating '\(self.location.resolvedVersionsFile.basename)'")
            return try await self.resolveAndUpdateResolvedFile(
                root: root,
                explicitProduct: explicitProduct,
                forceResolution: forceResolution,
                constraints: [],
                observabilityScope: observabilityScope
            )
        }
    }

    private func computeResolvedFileOriginHash(root: PackageGraphRootInput) throws -> String {
        var content = try root.packages.reduce(into: "") { partial, element in
            let path = try ManifestLoader.findManifest(
                packagePath: element,
                fileSystem: self.fileSystem,
                currentToolsVersion: self.currentToolsVersion
            )
            try partial.append(self.fileSystem.readFileContents(path))
        }
        content += root.dependencies.reduce(into: "") { partial, element in
            partial += element.locationString
        }
        return content.sha256Checksum
    }

    @discardableResult
    func _resolveBasedOnResolvedVersionsFile(
        root: PackageGraphRootInput,
        explicitProduct: String?,
        observabilityScope: ObservabilityScope
    ) async throws -> DependencyManifests {
        let (manifests, precomputationResult) = try await self.tryResolveBasedOnResolvedVersionsFile(
            root: root,
            explicitProduct: explicitProduct,
            observabilityScope: observabilityScope
        )
        switch precomputationResult {
        case .notRequired:
            return manifests
        case .required(reason: .errorsPreviouslyReported):
            return manifests
        case .required(let reason):
            // FIXME: ideally this is not done based on a side-effect
            let reasonString = Self.format(workspaceResolveReason: reason)
            if !self.fileSystem.exists(self.location.resolvedVersionsFile) {
                observabilityScope
                    .emit(
                        error: "a resolved file is required when automatic dependency resolution is disabled and should be placed at \(self.location.resolvedVersionsFile.pathString). \(reasonString)"
                    )
            } else {
                observabilityScope
                    .emit(
                        error: "an out-of-date resolved file was detected at \(self.location.resolvedVersionsFile.pathString), which is not allowed when automatic dependency resolution is disabled; please make sure to update the file to reflect the changes in dependencies. \(reasonString)"
                    )
            }
            return manifests
        }
    }

    /// Resolves the dependencies according to the entries present in the Package.resolved file.
    ///
    /// This method bypasses the dependency resolution and resolves dependencies
    /// according to the information in the resolved file.
    fileprivate func tryResolveBasedOnResolvedVersionsFile(
        root: PackageGraphRootInput,
        explicitProduct: String?,
        observabilityScope: ObservabilityScope
    ) async throws -> (DependencyManifests, ResolutionPrecomputationResult) {
        // Ensure the cache path exists.
        self.createCacheDirectories(observabilityScope: observabilityScope)

        // Populate the identity lookup cache via the Package.resolved.
        // This will only ever be done if the user has passed in `--force-resolved-versions`
        do {
            self.identityLookupCache.deriveCache(
                from: try self.resolvedPackagesStore.load().resolvedPackages,
                self.configuration.sourceControlToRegistryDependencyTransformation ?? .default,
                mirrors: self.mirrors
            )
        } catch {
            // If we cannot load the resolved file, send log to user and
            // continue.
            observabilityScope.emit(debug: "Unable to prepopulate identity lookup cache", underlyingError: error)
        }

        let rootManifests = try await self.loadRootManifests(
            packages: root.packages,
            observabilityScope: observabilityScope
        )
        let graphRoot = try PackageGraphRoot(
            input: root,
            manifests: rootManifests,
            explicitProduct: explicitProduct,
            dependencyMapper: self.dependencyMapper,
            observabilityScope: observabilityScope,
            enabledTraitsMap: self.enabledTraitsMap
        )

        // Load the `Package.resolved` store or abort now.
        guard let resolvedPackagesStore = observabilityScope.trap({ try self.resolvedPackagesStore.load() }),
              !observabilityScope.errorsReported
        else {
            let dependencyManifests = try await self.loadDependencyManifests(
                root: graphRoot,
                observabilityScope: observabilityScope
                )

            return (dependencyManifests,
                .notRequired
            )
        }

        // Determine which packages actually need to be cloned or re-checked-out before
        // touching the network. A package is "required" when workspace-state.json has no
        // record of it, or when its recorded checkout state does not match the resolved pin
        // in the Package.resolved.
        //
        // Computing this set first is important for --force-resolved-versions:
        // 1) If all checkouts are already correct then the set of required dependencies is empty
        //    and we skip both the prefetch and the checkout loops below
        // 2) This avoids any network access even when .build/repositories/ is absent (e.g. after
        //    moving the project to a different machine or container).
        //
        // Previously the prefetch loop ran over every resolved package unconditionally,
        // which caused RepositoryManager.performLookup to call fetchAndPopulateCache for
        // each one whenever the bare-repo cache (.build/repositories) was missing.
        let dependencies = await state.dependencies
        let requiredResolvedPackages = resolvedPackagesStore.resolvedPackages.values.filter { pin in
            // also compare the location in case it has changed
            guard let dependency = dependencies[comparingLocation: pin.packageRef] else {
                return true
            }
            switch dependency.state {
            case .sourceControlCheckout(let checkoutState):
                return !pin.state.equals(checkoutState)
            case .registryDownload(let version, _):
                return !pin.state.equals(version)
            case .edited, .fileSystem, .custom:
                return true
            }
        }

        // Prefetch containers for packages that need work, in parallel.
        //
        // RepositoryManager will deduplicate concurrent lookups for the same specifier,
        // so it is safe to fire these without additional coordination. We limit the set to
        // requiredResolvedPackages so that packages with valid existing checkouts never
        // trigger a bare-repo lookup (and therefore never trigger a network fetch when the
        // .build/repositories/ cache is unavailable).
        await withThrowingTaskGroup(of: Void.self) { taskGroup in
            for resolvedPackage in requiredResolvedPackages {
                let observabilityScope = observabilityScope.makeChildScope(
                    description: "requesting package containers",
                    metadata: resolvedPackage.packageRef.diagnosticsMetadata
                )

                let updateStrategy: ContainerUpdateStrategy = {
                    if self.configuration.skipDependenciesUpdates {
                        return .never
                    } else {
                        switch resolvedPackage.state {
                            case .branch(_, let revision):
                                return .ifNeeded(revision: revision)
                            case .revision(let revision):
                                return .ifNeeded(revision: revision)
                            case .version(_, .some(let revision)):
                                return .ifNeeded(revision: revision)
                            case .version(_, .none):
                                return .always
                        }
                    }
                }()

                taskGroup.addTask {
                    _ = try await self.packageContainerProvider.getContainer(
                        for: resolvedPackage.packageRef,
                        updateStrategy: updateStrategy,
                        observabilityScope: observabilityScope
                    )
                }
            }
        }

        // Check out only the packages that are actually needed.
        await withThrowingTaskGroup(of: Void.self) { taskGroup in
            for resolvedPackage in requiredResolvedPackages {
                let observabilityScope = observabilityScope.makeChildScope(
                    description: "retrieving resolved package versions for dependencies",
                    metadata: resolvedPackage.packageRef.diagnosticsMetadata
                )
                taskGroup.addTask {
                    await observabilityScope.trap {
                        switch resolvedPackage.packageRef.kind {
                        case .localSourceControl, .remoteSourceControl:
                            _ = try await self.checkoutRepository(
                                package: resolvedPackage.packageRef,
                                at: resolvedPackage.state,
                                observabilityScope: observabilityScope
                            )
                        case .registry:
                            _ = try await self.downloadRegistryArchive(
                                package: resolvedPackage.packageRef,
                                at: resolvedPackage.state,
                                observabilityScope: observabilityScope
                            )
                        default:
                            throw InternalError("invalid resolved package type \(resolvedPackage.packageRef.kind)")
                        }
                    }
                }
            }
        }

        let currentManifests = try await self.loadDependencyManifests(
            root: graphRoot,
            automaticallyAddManagedDependencies: true,
            observabilityScope: observabilityScope
        )
        
        try await self.updateBinaryArtifacts(
            manifests: currentManifests,
            addedOrUpdatedPackages: [],
            observabilityScope: observabilityScope
        )

        // Update prebuilts
        try await self.updatePrebuilts(
            manifests: currentManifests,
            addedOrUpdatedPackages: [],
            observabilityScope: observabilityScope
        )

        // Update traits; validation check
        try await self.validateUpdatedTraits(
            manifests: currentManifests,
            addedOrUpdatedPackages: [],
            observabilityScope: observabilityScope
        )

        let precomputationResult = try await self.precomputeResolution(
            root: graphRoot,
            dependencyManifests: currentManifests,
            resolvedPackagesStore: resolvedPackagesStore,
            constraints: [],
            observabilityScope: observabilityScope
        )

        return (currentManifests, precomputationResult)
    }

    /// Implementation of resolve(root:diagnostics:).
    ///
    /// The extra constraints will be added to the main requirements.
    /// It is useful in situations where a requirement is being
    /// imposed outside of manifest and `Package.resolved` file. E.g., when using a command
    /// like `$ swift package resolve foo --version 1.0.0`.
    @discardableResult
    func resolveAndUpdateResolvedFile(
        root: PackageGraphRootInput,
        explicitProduct: String? = nil,
        forceResolution: Bool,
        constraints: [PackageContainerConstraint],
        observabilityScope: ObservabilityScope
    ) async throws -> DependencyManifests {
        // Ensure the cache path exists and validate that edited dependencies.
        self.createCacheDirectories(observabilityScope: observabilityScope)

        // Load the root manifests and currently checked out manifests.
        let rootManifests = try await self.loadRootManifests(
            packages: root.packages,
            observabilityScope: observabilityScope
        )
        let rootManifestsMinimumToolsVersion = rootManifests.values.map(\.toolsVersion).min() ?? ToolsVersion.current
        let resolvedFileOriginHash = try self.computeResolvedFileOriginHash(root: root)

        // Load the current manifests.
        let graphRoot = try PackageGraphRoot(
            input: root,
            manifests: rootManifests,
            explicitProduct: explicitProduct,
            dependencyMapper: self.dependencyMapper,
            observabilityScope: observabilityScope,
            enabledTraitsMap: self.enabledTraitsMap
        )

        let currentManifests = try await self.loadDependencyManifests(
            root: graphRoot,
            observabilityScope: observabilityScope
        )

        guard !observabilityScope.errorsReported else {
            return currentManifests
        }

        // load and update the `Package.resolved` store with any changes from loading the top level dependencies
        guard let resolvedPackagesStore = await self.loadAndUpdateResolvedPackagesStore(
            dependencyManifests: currentManifests,
            rootManifestsMinimumToolsVersion: rootManifestsMinimumToolsVersion,
            observabilityScope: observabilityScope
        ), !observabilityScope.errorsReported else {
            // abort if `Package.resolved` store reported any errors.
            return currentManifests
        }

        // Compute the missing package identities.
        let missingPackages = try currentManifests.missingPackages

        // Compute if we need to run the resolver. We always run the resolver if
        // there are extra constraints.
        if !missingPackages.isEmpty {
            delegate?.willResolveDependencies(reason: .newPackages(packages: Array(missingPackages)))
        } else if !constraints.isEmpty || forceResolution {
            delegate?.willResolveDependencies(reason: .forced)
        } else {
            let result = try await self.precomputeResolution(
                root: graphRoot,
                dependencyManifests: currentManifests,
                resolvedPackagesStore: resolvedPackagesStore,
                constraints: constraints,
                observabilityScope: observabilityScope
            )

            switch result {
            case .notRequired:
                // since nothing changed we can exit early,
                // but need update resolved file and download an missing binary artifact
                try await self.saveResolvedFile(
                    resolvedPackagesStore: resolvedPackagesStore,
                    dependencyManifests: currentManifests,
                    originHash: resolvedFileOriginHash,
                    rootManifestsMinimumToolsVersion: rootManifestsMinimumToolsVersion,
                    observabilityScope: observabilityScope
                )

                try await self.updateBinaryArtifacts(
                    manifests: currentManifests,
                    addedOrUpdatedPackages: [],
                    observabilityScope: observabilityScope
                )

                try await self.updatePrebuilts(
                    manifests: currentManifests,
                    addedOrUpdatedPackages: [],
                    observabilityScope: observabilityScope
                )

                try await self.validateUpdatedTraits(
                    manifests: currentManifests,
                    addedOrUpdatedPackages: [],
                    observabilityScope: observabilityScope
                )

                return currentManifests
            case .required(let reason):
                delegate?.willResolveDependencies(reason: reason)
            }
        }

        // Create the constraints; filter unused dependencies.
        var computedConstraints = [PackageContainerConstraint]()
        computedConstraints += currentManifests.editedPackagesConstraints
        computedConstraints += try graphRoot.constraints(self.enabledTraitsMap) + constraints


        // Perform dependency resolution.
        let (packagesToWarm, prefetchedContainers) = await self.prefetchContainers(
            rootManifests: rootManifests,
            rootDependencies: root.dependencies,
            observabilityScope: observabilityScope
        )
        let resolver = try self.createResolver(
            resolvedPackages: resolvedPackagesStore.resolvedPackages,
            prefetchPackages: packagesToWarm,
            prefetchedContainers: prefetchedContainers,
            observabilityScope: observabilityScope
        )
        self.activeResolver = resolver

        let result = await self.resolveDependencies(
            resolver: resolver,
            constraints: computedConstraints,
            observabilityScope: observabilityScope
        )

        // todo bp; using the result from resolution, inject new dependency nodes/manifests to load
        // re: multiple majors while maintaining their modified id

        // Reset the active resolver.
        self.activeResolver = nil

        guard !observabilityScope.errorsReported else {
            return currentManifests
        }

        // Update the checkouts with dependency resolution result.
        let packageStateChanges = await self.updateDependenciesCheckouts(
            root: graphRoot,
            updateResults: result,
            observabilityScope: observabilityScope
        )
        guard !observabilityScope.errorsReported else {
            return currentManifests
        }

        // Update the `Package.resolved` store.
        let updatedDependencyManifests = try await self.loadDependencyManifests(
            root: graphRoot,
            observabilityScope: observabilityScope
        )

        // If we still have missing packages, something is fundamentally wrong with the resolution of the graph
        let possibleMissingPackages = try updatedDependencyManifests.missingPackages
        var stillMissingPackages: [PackageReference] = []
        for pkg in possibleMissingPackages {
            if await !self.state.isMultiMajor(identity: pkg.identity) {
                stillMissingPackages.append(pkg)
            }
        }
        guard stillMissingPackages.isEmpty else {
            observabilityScope.emit(BinaryArtifactsManagerError.exhaustedAttempts(missing: stillMissingPackages))
            return updatedDependencyManifests
        }

        // Update the resolved file.
        try await self.saveResolvedFile(
            resolvedPackagesStore: resolvedPackagesStore,
            dependencyManifests: updatedDependencyManifests,
            originHash: resolvedFileOriginHash,
            rootManifestsMinimumToolsVersion: rootManifestsMinimumToolsVersion,
            observabilityScope: observabilityScope
        )

        let addedOrUpdatedPackages = packageStateChanges.compactMap { $0.1.isAddedOrUpdated ? $0.0 : nil }

        try await self.updateBinaryArtifacts(
            manifests: updatedDependencyManifests,
            addedOrUpdatedPackages: addedOrUpdatedPackages,
            observabilityScope: observabilityScope
        )

        try await self.updatePrebuilts(
            manifests: updatedDependencyManifests,
            addedOrUpdatedPackages: addedOrUpdatedPackages,
            observabilityScope: observabilityScope
        )

        // Update traits; validation check.
        try await self.validateUpdatedTraits(
            manifests: updatedDependencyManifests,
            addedOrUpdatedPackages: addedOrUpdatedPackages,
            observabilityScope: observabilityScope
        )

        return updatedDependencyManifests
    }

    /// Updates the current working checkouts i.e. clone or remove based on the
    /// provided dependency resolution result.
    ///
    /// - Parameters:
    ///   - updateResults: The updated results from dependency resolution.
    ///   - diagnostics: The diagnostics engine that reports errors, warnings
    ///     and notes.
    ///   - updateBranches: If the branches should be updated in case they're pinned.
    @discardableResult
    fileprivate func updateDependenciesCheckouts(
        root: PackageGraphRoot,
        updateResults: PubGrubDependencyResolver.ResolutionResult,
        updateBranches: Bool = false,
        observabilityScope: ObservabilityScope
    ) async -> [(PackageReference, PackageStateChange)] {
        // Get the update package states from resolved results.

        guard let packageStateChanges = await observabilityScope.trap({
            try await self.computePackageStateChanges(
                root: root,
                resolvedDependencies: updateResults,
                updateBranches: updateBranches,
                observabilityScope: observabilityScope
            )
        }) else {
            return []
        }

        // First remove the checkouts that are no longer required.
        for (packageRef, state) in packageStateChanges {
            await observabilityScope.makeChildScope(
                description: "removing unneeded checkouts",
                metadata: packageRef.diagnosticsMetadata
            ).trap {
                switch state {
                case .added, .updated, .unchanged:
                    break
                case .removed:
                    try await self.remove(package: packageRef)
                }
            }
        }

        // Update or clone new packages.
        for (packageRef, state) in packageStateChanges {
            await observabilityScope.makeChildScope(
                description: "updating or cloning new packages",
                metadata: packageRef.diagnosticsMetadata
            ).trap {
                switch state {
                case .added(let state):
                    _ = try await self.updateDependency(
                        package: packageRef,
                        requirement: state.requirement,
                        productFilter: state.products,
                        observabilityScope: observabilityScope
                    )
                case .updated(let state):
                    _ = try await self.updateDependency(
                        package: packageRef,
                        requirement: state.requirement,
                        productFilter: state.products,
                        observabilityScope: observabilityScope
                    )
                case .removed, .unchanged:
                    break
                }
            }
        }

        // Inform the delegate if nothing was updated.
        if packageStateChanges.filter({ $0.1 == .unchanged }).count == packageStateChanges.count {
            delegate?.dependenciesUpToDate()
        }

        return packageStateChanges
    }

    private func updateDependency(
        package: PackageReference,
        requirement: PackageStateChange.Requirement,
        productFilter: ProductFilter,
        observabilityScope: ObservabilityScope
    ) async throws -> AbsolutePath {
        switch requirement {
        case .multipleMajorVersions(let versions):
            // todo bp
            MultiMajorVersions.log("[MultiMajor][2-Checkouts] checking out '\(package.identity)' at \(versions.sorted().map(\.description).joined(separator: ", "))")
            let container = try await packageContainerProvider.getContainer(
                for: package,
                updateStrategy: ContainerUpdateStrategy.never,
                observabilityScope: observabilityScope
            )

            var repos: [AbsolutePath] = []

            if let container = container as? SourceControlPackageContainer {
                // todo bp get available versions, consolidate all nodes.
                // todo: should oNLY  ever match the version specifier in the identity to the version needed here?
                for version in versions {
                    guard let tag = await container.getTag(for: version) else {
                        throw try await InternalError(
                            "unable to get tag for \(package) \(version); available versions \(container.versionsDescending())"
                        )
                    }

                    let revision = try container.getRevision(forTag: tag)
                    try container.checkIntegrity(version: version, revision: revision)

                    // TODO BP: need a way to group all the nodes representing major versions together,
                    // nest them underneath a directory in checkouts/ with the same base name of the original
                    // package id.
                    let repo = try await self.checkoutRepository(
                        package: package,
                        at: .version(version, revision: revision),
                        isMultipleMajor: true,
                        observabilityScope: observabilityScope
                    )
                    repos.append(repo)
                }
            } else {
                throw InternalError("MULTI MAJOR for \(package.identity) of type \(package.kind)")
            }

            if let repo = repos.first {
                return repo
            } else {
                throw InternalError("No file found for multi majors -- this error is placeholder")
            }

        case .version(let version):
            let container = try await packageContainerProvider.getContainer(
                for: package,
                updateStrategy: ContainerUpdateStrategy.never,
                observabilityScope: observabilityScope
            )

            if let container = container as? SourceControlPackageContainer {
                // FIXME: We need to get the revision here, and we don't have a
                // way to get it back out of the resolver which is very
                // annoying. Maybe we should make an SPI on the provider for this?
                guard let tag = await container.getTag(for: version) else {
                    throw try await InternalError(
                        "unable to get tag for \(package) \(version); available versions \(container.versionsDescending())"
                    )
                }
                let revision = try container.getRevision(forTag: tag)
                try container.checkIntegrity(version: version, revision: revision)
                return try await self.checkoutRepository(
                    package: package,
                    at: .version(version, revision: revision),
                    isMultipleMajor: false,
                    observabilityScope: observabilityScope
                )
            } else if let _ = container as? RegistryPackageContainer {
                return try await self.downloadRegistryArchive(
                    package: package,
                    at: version,
                    observabilityScope: observabilityScope
                )
            } else if let customContainer = container as? CustomPackageContainer {
                let path = try customContainer.retrieve(at: version, observabilityScope: observabilityScope)
                let dependency = try ManagedDependency(
                    packageRef: package,
                    state: .custom(version: version, path: path),
                    subpath: RelativePath(validating: "")
                )
                await self.state.add(dependency: dependency)
                try await self.state.save()
                return path
            } else {
                throw InternalError("invalid container for \(package.identity) of type \(package.kind)")
            }

        case .revision(let revision, .none):
            return try await self.checkoutRepository(
                package: package,
                at: .revision(revision),
                isMultipleMajor: false,
                observabilityScope: observabilityScope
            )

        case .revision(let revision, .some(let branch)):
            return try await self.checkoutRepository(
                package: package,
                at: .branch(name: branch, revision: revision),
                isMultipleMajor: false,
                observabilityScope: observabilityScope
            )

        case .unversioned:
            let dependency = try ManagedDependency.fileSystem(packageRef: package)
            // this is silly since we just created it above, but no good way to force cast it and extract the path
            guard case .fileSystem(let path) = dependency.state else {
                throw InternalError("invalid package type: \(package.kind)")
            }

            await self.state.add(dependency: dependency)
            try await self.state.save()
            return path
        }
    }

    public enum ResolutionPrecomputationResult: Equatable {
        case required(reason: WorkspaceResolveReason)
        case notRequired

        public var isRequired: Bool {
            switch self {
            case .required: return true
            case .notRequired: return false
            }
        }
    }

    @available(*, deprecated, renamed: "precomputeResolution(root:dependencyManifests:resolvedPackagesStore:constraints:observabilityScope:)", message: "Renamed for consistency with the actual name of the feature")
    public func precomputeResolution(
        root: PackageGraphRoot,
        dependencyManifests: DependencyManifests,
        pinsStore: ResolvedPackagesStore,
        constraints: [PackageContainerConstraint],
        observabilityScope: ObservabilityScope
    ) async throws -> ResolutionPrecomputationResult {
        try await self.precomputeResolution(
            root: root,
            dependencyManifests: dependencyManifests,
            resolvedPackagesStore: pinsStore,
            constraints: constraints,
            observabilityScope: observabilityScope
        )
    }

    /// Computes if dependency resolution is required based on input constraints and `Package.resolved` file.
    ///
    /// - Returns: Returns a result defining whether dependency resolution is required and the reason for it.
    // @testable internal
    public func precomputeResolution(
        root: PackageGraphRoot,
        dependencyManifests: DependencyManifests,
        resolvedPackagesStore: ResolvedPackagesStore,
        constraints: [PackageContainerConstraint],
        observabilityScope: ObservabilityScope
    ) async throws -> ResolutionPrecomputationResult {
        let computedConstraints =
        try root.constraints(self.enabledTraitsMap) +
            // Include constraints from the manifests in the graph root.
        root.manifests.values.flatMap { try $0.dependencyConstraints(productFilter: .everything, self.enabledTraitsMap[$0]) } +
            dependencyManifests.dependencyConstraints +
            constraints

        let precomputationProvider = ResolverPrecomputationProvider(
            root: root,
            dependencyManifests: dependencyManifests
        )
        let resolver = PubGrubDependencyResolver(
            provider: precomputationProvider,
            resolvedPackages: resolvedPackagesStore.resolvedPackages,
            observabilityScope: observabilityScope
        )
        let result = await resolver.solve(constraints: computedConstraints)

        guard !observabilityScope.errorsReported else {
            return .required(reason: .errorsPreviouslyReported)
        }

        switch result {
        case .success:
            return .notRequired
        case .failure(ResolverPrecomputationError.missingPackage(let package)):
            return .required(reason: .newPackages(packages: [package]))
        case .failure(ResolverPrecomputationError.differentRequirement(let package, let state, let requirement)):
            return .required(reason: .packageRequirementChange(
                package: package,
                state: state,
                requirement: requirement
            ))
        case .failure(let error):
            return .required(reason: .other("\(error.interpolationDescription)"))
        }
    }

    /// Validates that each checked out managed dependency has an entry in `Package.resolved` store.
    private func loadAndUpdateResolvedPackagesStore(
        dependencyManifests: DependencyManifests,
        rootManifestsMinimumToolsVersion: ToolsVersion,
        observabilityScope: ObservabilityScope
    ) async -> ResolvedPackagesStore? {
        guard let resolvedPackagesStore = observabilityScope.trap({ try self.resolvedPackagesStore.load() }) else {
            return nil
        }

        guard let requiredDependencies = observabilityScope
            .trap({ try
                dependencyManifests.requiredPackages.filter(\.kind.isResolvable) })
        else {
            return nil
        }
        for dependency in await self.state.dependencies.filter(\.packageRef.kind.isResolvable) {
            // a required dependency that is already loaded (managed) should be represented in the `Package.resolved` store.
            // also comparing location as it may have changed at this point
            if requiredDependencies.contains(where: { $0.equalsIncludingLocation(dependency.packageRef) }) {
                // if resolved package is not found, or location is different (it may have changed at this point) add it
                if resolvedPackagesStore.resolvedPackages[comparingLocation: dependency.packageRef] == .none {
                    resolvedPackagesStore.add(dependency)
                }
            } else if let pin = resolvedPackagesStore.resolvedPackages[dependency.packageRef.identity] {
                // otherwise, it should *not* be in the `Package.resolved` store.
                resolvedPackagesStore.remove(pin)
            }
        }

        return resolvedPackagesStore
    }

    /// This enum represents state of an external package.
    public enum PackageStateChange: Equatable, CustomStringConvertible {
        /// The requirement imposed by the the state.
        public enum Requirement: Equatable, CustomStringConvertible {
            /// A version requirement.
            case version(Version)

            /// A revision requirement.
            case revision(Revision, branch: String?)

            case unversioned

            case multipleMajorVersions([Version])

            public var description: String {
                switch self {
                case .version(let version):
                    return "requirement(\(version))"
                case .revision(let revision, let branch):
                    return "requirement(\(revision) \(branch ?? ""))"
                case .unversioned:
                    return "requirement(unversioned)"
                case .multipleMajorVersions(let versions):
                    return "requirement(\(versions.map(\.description).joined(separator: ", ")))"
                }
            }

            public var prettyPrinted: String {
                switch self {
                case .version(let version):
                    return "\(version)"
                case .revision(let revision, let branch):
                    return "\(revision) \(branch ?? "")"
                case .unversioned:
                    return "unversioned"
                case .multipleMajorVersions(let versions):
                    return "\(versions.map(\.description).joined(separator: ", "))"
                }
            }
        }

        public struct State: Equatable {
            public let requirement: Requirement
            public let products: ProductFilter
            public init(requirement: Requirement, products: ProductFilter) {
                self.requirement = requirement
                self.products = products
            }
        }

        /// The package is added.
        case added(State)

        /// The package is removed.
        case removed

        /// The package is unchanged.
        case unchanged

        /// The package is updated.
        case updated(State)

        public var description: String {
            switch self {
            case .added(let requirement):
                return "added(\(requirement))"
            case .removed:
                return "removed"
            case .unchanged:
                return "unchanged"
            case .updated(let requirement):
                return "updated(\(requirement))"
            }
        }

        public var isAddedOrUpdated: Bool {
            switch self {
            case .added, .updated:
                return true
            case .unchanged, .removed:
                return false
            }
        }
    }

    /// Resolves the dependencies of `root` as `_updateDependencies(dryRun: true)` would, with every pin except
    /// those of `packages` kept.
    ///
    /// `Package.resolved` and the workspace's resolution state are not changed by the resolution result.
    /// As with `update --dry-run`, loading manifests may still create caches, fetch repositories, and
    /// repair managed dependencies (e.g. restore missing checkouts).
    ///
    /// A resolver failure is returned as `.failure` rather than emitted to `observabilityScope`;
    /// failures before resolution (e.g. loading manifests) are thrown.
    ///
    /// - Precondition: `observabilityScope` has no previously reported errors, since errors reported to it are
    ///   treated as failures of this call; use a dedicated child scope per call.
    /// - Important: Not safe to call concurrently on the same `Workspace` (it sets `activeResolver` and may
    ///   mutate workspace state while loading manifests).
    package func resolveDryRun(
        root: PackageGraphRootInput,
        unpinning packages: [PackageIdentity],
        observabilityScope: ObservabilityScope
    ) async throws -> Result<[(PackageReference, Workspace.PackageStateChange)], any Error> {
        // Create cache directories.
        self.createCacheDirectories(observabilityScope: observabilityScope)

        // Load the root manifests and currently checked out manifests.
        let rootManifests = try await self.loadRootManifests(
            packages: root.packages,
            observabilityScope: observabilityScope
        )
        let graphRoot = try PackageGraphRoot(
            input: root,
            manifests: rootManifests,
            dependencyMapper: self.dependencyMapper,
            observabilityScope: observabilityScope,
            enabledTraitsMap: self.enabledTraitsMap
        )
        let currentManifests = try await self.loadDependencyManifests(
            root: graphRoot,
            observabilityScope: observabilityScope
        )
        let resolvedPackagesStore = try self.resolvedPackagesStore.load()

        // The specific diagnostics have already been emitted.
        guard !observabilityScope.errorsReported else {
            throw Diagnostics.fatalError
        }

        let constraints = currentManifests.editedPackagesConstraints
            + (try graphRoot.constraints(self.enabledTraitsMap))
        let resolvedPackages = resolvedPackagesStore.resolvedPackages.filter { !packages.contains($0.key) }

        let result: Result<PubGrubDependencyResolver.ResolutionResult, any Error>
        if !self.configuration.skipDependenciesUpdates {
            guard let solved = try await self.solveKeepingResolvedPackages(
                graphRoot: graphRoot,
                dependencyManifests: currentManifests,
                resolvedPackages: resolvedPackages,
                constraints: constraints,
                observabilityScope: observabilityScope
            ) else {
                throw Diagnostics.fatalError
            }
            result = solved
        } else {
            let resolver = try self.createResolver(
                resolvedPackages: resolvedPackages,
                observabilityScope: observabilityScope
            )
            self.activeResolver = resolver
            os_signpost(.begin, name: SignpostName.pubgrub)
            result = await resolver.solve(constraints: constraints)
            os_signpost(.end, name: SignpostName.pubgrub)
            self.activeResolver = nil
        }

        switch result {
        case .success(let bindings):
            return .success(try await self.computePackageStateChanges(
                root: graphRoot,
                resolvedDependencies: bindings,
                updateBranches: true,
                observabilityScope: observabilityScope
            ))
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Solves `constraints` serving the `resolvedPackages` from their local manifests where possible, and
    /// retries with refreshed package containers if that local shortcut is insufficient.
    ///
    /// Returns `nil` if errors were reported to `observabilityScope` during the initial resolution.
    private func solveKeepingResolvedPackages(
        graphRoot: PackageGraphRoot,
        dependencyManifests: DependencyManifests,
        resolvedPackages: ResolvedPackagesStore.ResolvedPackages,
        constraints: [PackageContainerConstraint],
        observabilityScope: ObservabilityScope
    ) async throws -> Result<PubGrubDependencyResolver.ResolutionResult, any Error>? {
        let localProvider = ResolverPrecomputationProvider(
            root: graphRoot,
            dependencyManifests: dependencyManifests,
            currentToolsVersion: self.currentToolsVersion,
            allowedLocalPackageIdentities: Set(resolvedPackages.keys),
            fallbackProvider: self.packageContainerProvider
        )
        let resolver = try self.createResolver(
            provider: localProvider,
            resolvedPackages: resolvedPackages,
            skipUpdateForResolvedPackages: true,
            observabilityScope: observabilityScope
        )
        self.activeResolver = resolver

        os_signpost(.begin, name: SignpostName.pubgrub)
        let initialResult = await resolver.solve(constraints: constraints)
        os_signpost(.end, name: SignpostName.pubgrub)

        self.activeResolver = nil

        guard !observabilityScope.errorsReported else {
            return nil
        }

        guard case .failure(let error) = initialResult, Self.canRetryPartialUpdateWithRefreshedContainers(error) else {
            return initialResult
        }
        observabilityScope.emit(
            debug: "partial update could not be resolved using pinned dependency metadata alone; retrying with refreshed package containers"
        )

        let retryResolver = try self.createResolver(
            resolvedPackages: resolvedPackages,
            observabilityScope: observabilityScope
        )
        self.activeResolver = retryResolver
        os_signpost(.begin, name: SignpostName.pubgrub)
        let retryResult = await retryResolver.solve(constraints: constraints)
        os_signpost(.end, name: SignpostName.pubgrub)
        self.activeResolver = nil
        return retryResult
    }

    /// Computes states of the packages based on last stored state.
    fileprivate func computePackageStateChanges(
        root: PackageGraphRoot,
        resolvedDependencies: PubGrubDependencyResolver.ResolutionResult,
        updateBranches: Bool,
        observabilityScope: ObservabilityScope
    ) async throws -> [(PackageReference, PackageStateChange)] {
        // Load `Package.resolved` store and managed dependencies.
        let resolvedPackagesStore = try self.resolvedPackagesStore.load()
        var packageStateChanges: [PackageIdentity: (PackageReference, PackageStateChange)] = [:]

        // Set the states from resolved dependencies results.
        for binding in resolvedDependencies.bindings {
            // Get the existing managed dependency for this package ref, if any.

            // first find by identity only since edit location may be different by design
            var currentDependency = await self.state.dependencies[binding.package.identity]
            // Check if this is an edited dependency.
            if case .edited(let basedOn, _) = currentDependency?.state, let originalReference = basedOn?.packageRef {
                packageStateChanges[originalReference.identity] = (originalReference, .unchanged)
            } else {
                // if not edited, also compare by location since it may have changed
                currentDependency = await self.state.dependencies[comparingLocation: binding.package]
            }

            switch binding.boundVersion {
            case .excluded:
                throw InternalError("Unexpected excluded binding")

            case .unversioned:
                // Ignore the root packages.
                if root.packages.keys.contains(binding.package.identity) {
                    continue
                }

                if let currentDependency {
                    switch currentDependency.state {
                    case .fileSystem, .edited:
                        packageStateChanges[binding.package.identity] = (binding.package, .unchanged)
                    case .sourceControlCheckout:
                        let newState = PackageStateChange.State(requirement: .unversioned, products: binding.products)
                        packageStateChanges[binding.package.identity] = (binding.package, .updated(newState))
                    case .registryDownload:
                        throw InternalError("Unexpected unversioned binding for downloaded dependency")
                    case .custom:
                        throw InternalError("Unexpected unversioned binding for custom dependency")
                    }
                } else {
                    let newState = PackageStateChange.State(requirement: .unversioned, products: binding.products)
                    packageStateChanges[binding.package.identity] = (binding.package, .added(newState))
                }

            case .revision(let identifier, let branch):
                // Get the latest revision from the container.
                // TODO: replace with async/await when available
                guard let container = try await
                    packageContainerProvider.getContainer(
                        for: binding.package,
                        updateStrategy: .never,
                        observabilityScope: observabilityScope
                    )
                 as? SourceControlPackageContainer else {
                    throw InternalError(
                        "invalid container for \(binding.package) expected a SourceControlPackageContainer"
                    )
                }
                var revision = try container.getRevision(forIdentifier: identifier)
                let branch = branch ?? (identifier == revision.identifier ? nil : identifier)

                // If we have a branch and we shouldn't be updating the
                // branches, use the revision from resolved package instead (if present).
                if branch != nil, !updateBranches {
                    if case .branch(branch, let resolvedPackageRevision) = resolvedPackagesStore.resolvedPackages.values
                        .first(where: { $0.packageRef == binding.package })?.state
                    {
                        revision = Revision(identifier: resolvedPackageRevision)
                    }
                }

                // First check if we have this dependency.
                if let currentDependency {
                    // If current state and new state are equal, we don't need
                    // to do anything.
                    let newState: CheckoutState
                    if let branch {
                        newState = .branch(name: branch, revision: revision)
                    } else {
                        newState = .revision(revision)
                    }
                    if case .sourceControlCheckout(let checkoutState) = currentDependency.state,
                       checkoutState == newState
                    {
                        packageStateChanges[binding.package.identity] = (binding.package, .unchanged)
                    } else {
                        // Otherwise, we need to update this dependency to this revision.
                        let newState = PackageStateChange.State(
                            requirement: .revision(revision, branch: branch),
                            products: binding.products
                        )
                        packageStateChanges[binding.package.identity] = (binding.package, .updated(newState))
                    }
                } else {
                    let newState = PackageStateChange.State(
                        requirement: .revision(revision, branch: branch),
                        products: binding.products
                    )
                    packageStateChanges[binding.package.identity] = (binding.package, .added(newState))
                }

            case .version(let version):
                let stateChange: PackageStateChange
                let majorVersions = resolvedDependencies.multipleMajorVersionPackages[binding.package.identityWithoutMajor()]
                let majorVersionForIdentity = resolvedDependencies.majorVersionForIdentity(binding.package)
                switch currentDependency?.state {
                case .sourceControlCheckout(.version(version, _)), .registryDownload(version, _), .custom(version, _):
                    stateChange = .unchanged
                case .edited, .fileSystem, .sourceControlCheckout, .registryDownload, .custom:
                    if let majorVersionForIdentity {
                        stateChange = .updated(.init(requirement: .multipleMajorVersions([majorVersionForIdentity]), products: binding.products))
                    } else if let majorVersions {
                        stateChange = .updated(.init(requirement: .multipleMajorVersions(majorVersions.map({ $0 })), products: binding.products))
                    } else {
                        stateChange = .updated(.init(requirement: .version(version), products: binding.products))
                    }
                case nil:
                    // todo bp this is being run across every identity of major versions (dep, dep@1, dep@2 etc.)
                    if let majorVersionForIdentity {
                        stateChange = .added(.init(requirement: .multipleMajorVersions([majorVersionForIdentity]), products: binding.products))
                    } else if let majorVersions {
                        stateChange = .added(.init(requirement: .multipleMajorVersions(majorVersions.map({ $0 })), products: binding.products))
                    } else {
                        stateChange = .added(.init(requirement: .version(version), products: binding.products))
                    }
                }
                packageStateChanges[binding.package.identity] = (binding.package, stateChange)
            }
        }
        // Set the state of any old package that might have been removed.
        for packageRef in await self.state.dependencies.lazy.map(\.packageRef)
            where packageStateChanges[packageRef.identity] == nil
        {
            packageStateChanges[packageRef.identity] = (packageRef, .removed)
        }

        return Array(packageStateChanges.values)
    }

    /// Creates resolver for the workspace.
    fileprivate func createResolver(
        provider: PackageContainerProvider? = nil,
        resolvedPackages: ResolvedPackagesStore.ResolvedPackages,
        skipUpdateForResolvedPackages: Bool = false,
        prefetchPackages: [PackageReference] = [],
        prefetchedContainers: [PackageReference: any PackageContainer] = [:],
        observabilityScope: ObservabilityScope
    ) throws -> PubGrubDependencyResolver {
        var delegate: DependencyResolverDelegate
        let observabilityDelegate = ObservabilityDependencyResolverDelegate(
            observabilityScope: observabilityScope
        )
        if let workspaceDelegate = self.delegate {
            delegate = MultiplexResolverDelegate([
                observabilityDelegate,
                WorkspaceDependencyResolverDelegate(workspaceDelegate),
            ])
        } else {
            delegate = observabilityDelegate
        }

        return PubGrubDependencyResolver(
            provider: provider ?? packageContainerProvider,
            resolvedPackages: resolvedPackages,
            prefetchPackages: prefetchPackages,
            prefetchedContainers: prefetchedContainers,
            skipDependenciesUpdates: self.configuration.skipDependenciesUpdates,
            skipUpdateForResolvedPackages: skipUpdateForResolvedPackages,
            prefetchBasedOnResolvedFile: self.configuration.prefetchBasedOnResolvedFile,
            observabilityScope: observabilityScope,
            delegate: delegate
        )
    }

    /// Builds the list of packages to prefetch before PubGrub runs.
    /// Reads `Package.resolved` from disk for the full transitive closure
    /// (even during `swift package update` which clears the resolver's pins).
    /// Falls back to root manifest direct deps on fresh checkout.
    internal func prefetchPackages(
        rootManifests: [AbsolutePath: Manifest],
        rootDependencies: [PackageDependency] = [],
        observabilityScope: ObservabilityScope
    ) -> [PackageReference] {
        // Current root URLs by identity (override deps win), to skip warming packages whose URL changed.
        let rootRemoteLocations = Dictionary(
            (rootManifests.values.flatMap(\.dependencies) + rootDependencies).compactMap { dep -> (PackageIdentity, String)? in
                guard case .sourceControl(let settings) = dep,
                      case .remote(let url) = settings.location else { return nil }
                return (settings.identity, url.absoluteString)
            },
            uniquingKeysWith: { _, last in last }
        )

        // Identities overridden to a non-remote dependency, or provided by a root package, must not be
        // warmed as remote.
        let locallyOverriddenIdentities = Set(rootDependencies.compactMap { dep -> PackageIdentity? in
            if case .sourceControl(let settings) = dep, case .remote = settings.location { return nil }
            return dep.identity
        }).union(rootManifests.values.map(\.packageIdentity))

        // Prefer Package.resolved on disk — full transitive closure.
        do {
            let store = try self.resolvedPackagesStore.load()
            let packages = store.resolvedPackages.values.compactMap { resolved -> PackageReference? in
                switch resolved.state {
                case .branch, .revision:
                    return nil
                case .version:
                    // Only remote packages need warming; a local one clobbers overrides.
                    guard case .remoteSourceControl(let resolvedURL) = resolved.packageRef.kind else { return nil }
                    if locallyOverriddenIdentities.contains(resolved.packageRef.identity) {
                        return nil // overridden to a local/non-remote dependency
                    }
                    if let rootURL = rootRemoteLocations[resolved.packageRef.identity],
                       rootURL != resolvedURL.absoluteString {
                        // URL changed since Package.resolved; skip so the warm container can't pin the stale location.
                        observabilityScope.emit(
                            debug: "not prefetching '\(resolved.packageRef.identity)': root URL '\(rootURL)' differs from resolved '\(resolvedURL.absoluteString)'"
                        )
                        return nil
                    }
                    return resolved.packageRef
                }
            }
            if !packages.isEmpty {
                return packages
            }
        } catch {
            observabilityScope.emit(
                info: "unable to load Package.resolved for prefetching; falling back to root manifest dependencies",
                underlyingError: error
            )
        }

        // Fresh checkout: no Package.resolved. Use root manifest deps, once per identity.
        var seenIdentities = Set<PackageIdentity>()
        return rootManifests.values.flatMap(\.dependencies).compactMap { dep in
            guard case .sourceControl(let settings) = dep,
                  case .remote(let url) = settings.location else { return nil }
            guard !locallyOverriddenIdentities.contains(settings.identity) else { return nil }
            switch settings.requirement {
            case .branch, .revision:
                return nil
            case .exact, .range:
                guard seenIdentities.insert(settings.identity).inserted else { return nil }
                return PackageReference.remoteSourceControl(
                    identity: settings.identity, url: url
                )
            }
        }
    }

    internal func prefetchContainers(
        rootManifests: [AbsolutePath: Manifest],
        rootDependencies: [PackageDependency] = [],
        observabilityScope: ObservabilityScope
    ) async -> (packagesToWarm: [PackageReference], prefetchedContainers: [PackageReference: any PackageContainer]) {
        let editedIdentities = await Set(self.state.dependencies.filter {
            if case .edited = $0.state { return true }
            return false
        }.map(\.packageRef.identity))
        let packagesToWarm = self.prefetchPackages(
            rootManifests: rootManifests,
            rootDependencies: rootDependencies,
            observabilityScope: observabilityScope
        ).filter { !editedIdentities.contains($0.identity) }

        guard self.configuration.prefetchBasedOnResolvedFile else {
            return (packagesToWarm, [:])
        }

        let updateStrategy: ContainerUpdateStrategy = self.configuration.skipDependenciesUpdates ? .never : .always
        let prefetched = await withTaskGroup(of: (PackageReference, (any PackageContainer)?).self) { group in
            for package in packagesToWarm {
                group.addTask {
                    do {
                        // Use the same provider as the resolver (which honors a custom package container
                        // provider), since these containers are handed to it: bypassing it would fetch
                        // packages the custom provider is meant to supply, and override its containers.
                        let container = try await self.packageContainerProvider.getContainer(
                            for: package,
                            updateStrategy: updateStrategy,
                            observabilityScope: observabilityScope
                        )
                        return (package, container)
                    } catch {
                        observabilityScope.emit(
                            debug: "prefetch failed for '\(package.identity)'",
                            underlyingError: error
                        )
                        return (package, nil)
                    }
                }
            }
            var result = [PackageReference: any PackageContainer]()
            for await (ref, container) in group {
                if let container { result[ref] = container }
            }
            return result
        }
        return (packagesToWarm, prefetched)
    }

    /// Runs the dependency resolver based on constraints provided and returns the results.
    fileprivate func resolveDependencies(
        resolver: PubGrubDependencyResolver,
        constraints: [PackageContainerConstraint],
        observabilityScope: ObservabilityScope
    ) async -> PubGrubDependencyResolver.ResolutionResult {
        os_signpost(.begin, name: SignpostName.pubgrub)
        let result = await resolver.solve(constraints: constraints)
        os_signpost(.end, name: SignpostName.pubgrub)

        // Take an action based on the result.
        switch result {
        case .success(let resolutionResult):
            // Detect which packages are slated for multiple major versions:
            if !resolutionResult.multipleMajorVersionPackages.isEmpty {
                var multipleMajorAssignments: [PackageReference: [DependencyResolverBinding]] = [:]
                // Organize the assignments accordingly;
                for (pkg, versions) in resolutionResult.multipleMajorVersionPackages {
                    let assignmentsForPkg = resolutionResult.bindings.filter({ $0.package.identity.description.hasPrefix(pkg.identity.description) })
                    multipleMajorAssignments[pkg, default: []].append(contentsOf: assignmentsForPkg)
                }
                for (pkg, binding) in multipleMajorAssignments {
                    MultiMajorVersions.log("[MultiMajor][1-Resolution] '\(pkg.identity)' resolved to: \(binding.map({ "\($0.package.identity) -> \($0.boundVersion.description)" }).joined(separator: ", "))")
                }
            }

            return resolutionResult
        case .failure(let error):
            observabilityScope.emit(error)
            return .init()
        }
    }

    // Only retry partial-update failures caused by the local-precomputation shortcut
    // itself (missing or mismatched local manifests). Other errors — manifest parsing,
    // registry, tools-version, PubGrub unresolvable — will fail again with refreshed
    // containers, so they are surfaced directly.
    private static func canRetryPartialUpdateWithRefreshedContainers(_ error: Error) -> Bool {
        error is ResolverPrecomputationError
    }

    /// Create the cache directories.
    fileprivate func createCacheDirectories(observabilityScope: ObservabilityScope) {
        observabilityScope.trap {
            try fileSystem.createDirectory(self.repositoryManager.path, recursive: true)
            try fileSystem.createDirectory(self.location.repositoriesCheckoutsDirectory, recursive: true)
            try fileSystem.createDirectory(self.location.artifactsDirectory, recursive: true)
        }
    }
}

private struct WorkspaceDependencyResolverDelegate: DependencyResolverDelegate {
    private weak var workspaceDelegate: Workspace.Delegate?
    private let resolving = ThreadSafeKeyValueStore<PackageIdentity, Bool>()

    init(_ delegate: Workspace.Delegate) {
        self.workspaceDelegate = delegate
    }

    func willResolve(term: Term) {
        // this may be called multiple time by the resolver for various version ranges, but we only want to propagate
        // once since we report at package level
        self.resolving.memoize(term.node.package.identity) {
            self.workspaceDelegate?.willComputeVersion(
                package: term.node.package.identity,
                location: term.node.package.locationString
            )
            return true
        }
    }

    func didResolve(term: Term, version: Version, duration: DispatchTimeInterval) {
        self.workspaceDelegate?.didComputeVersion(
            package: term.node.package.identity,
            location: term.node.package.locationString,
            version: version.description,
            duration: duration
        )
    }

    // noop
    func derived(term: Term) {}
    func conflict(conflict: Incompatibility) {}
    func satisfied(term: Term, by assignment: Assignment, incompatibility: Incompatibility) {}
    func partiallySatisfied(
        term: Term,
        by assignment: Assignment,
        incompatibility: Incompatibility,
        difference: Term
    ) {}
    func failedToResolve(incompatibility: Incompatibility) {}
    func solved(result: [DependencyResolverBinding]) {}
}

// FIXME: the manifest loading logic should be changed to use identity instead of location once identity is unique
// at that time we should remove this
// @available(*, deprecated)
extension PackageDependency {
    var locationString: String {
        switch self {
        case .fileSystem(let settings):
            return settings.path.pathString
        case .sourceControl(let settings):
            switch settings.location {
            case .local(let path):
                return path.pathString
            case .remote(let url):
                return url.absoluteString
            }
        case .registry:
            // FIXME: placeholder
            return self.identity.description
        }
    }
}

extension Workspace.ManagedDependencies {
    fileprivate func hasEditedDependencies() -> Bool {
        self.contains(where: {
            switch $0.state {
            case .edited:
                return true
            default:
                return false
            }
        })
    }
}
