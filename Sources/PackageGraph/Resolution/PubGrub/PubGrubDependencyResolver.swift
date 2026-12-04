//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2019-2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics
import _Concurrency
import Dispatch
import class Foundation.NSLock
import OrderedCollections
public import PackageModel
public import struct TSCUtility.Version

/// The solver that is able to transitively resolve a set of package constraints
/// specified by a root package.
public struct PubGrubDependencyResolver {
    /// The type of the constraints the resolver operates on.
    public typealias Constraint = PackageContainerConstraint

    /// the mutable state that get computed
    internal final class State {
        /// The root package reference.
        let root: DependencyResolutionNode

        /// The list of packages that are overridden in the graph. A local package reference will
        /// always override any other kind of package reference and branch-based reference will override
        /// version-based reference.
        let overriddenPackages: [PackageReference: (version: BoundVersion, products: ProductFilter)]

        /// A collection of all known incompatibilities matched to the packages they
        /// refer to. This means an incompatibility can occur several times.
        public private(set) var incompatibilities: [DependencyResolutionNode: [Incompatibility]] = [:]

        /// The resolver's own accumulated view of enabled traits per package, fed incrementally by
        /// `addIncompatibility` and `requestTraits` as the resolver discovers each parent's request.
        /// A single `DependencyResolutionNode` only ever carries whichever parent edge constructed it.
        private let traitRequests: TraitRequests

        /// Already-decided packages whose `traitRequests` entry changed *after* they were
        /// decided - detected inline in `addIncompatibility`, the instant a new request for an
        /// already-decided package's traits arrives.
        public var decisionsToRepair: Set<DependencyResolutionNode> = []

        /// Packages for which the resolver has observed two positive requirements pinned to
        /// different, individually-single major versions (e.g. one dependent wants 1.x, another
        /// wants 2.x) - detected inline in `derive`, the instant the conflicting term arrives.
        /// For now this is purely observational; see `Term.intersect(withRequirement:andPolarity:)`
        /// for how the solver avoids failing resolution over it.
        public private(set) var multipleMajorVersionPackages: [PackageReference: Set<Int>] = [:]

        /// The current best guess for a solution satisfying all requirements.
        public private(set) var solution: PartialSolution

        private let lock = NSLock()

        init(root: DependencyResolutionNode,
             overriddenPackages: [PackageReference: (version: BoundVersion, products: ProductFilter)] = [:],
             traitRequests: TraitRequests = TraitRequests(),
             solution: PartialSolution = PartialSolution())
        {
            self.root = root
            self.overriddenPackages = overriddenPackages
            self.traitRequests = traitRequests
            self.solution = solution
        }

        func addIncompatibility(_ incompatibility: Incompatibility, at location: LogLocation) {
            self.lock.withLock {
                for package in incompatibility.terms.map(\.node) {
                    // Pre-resolution computation ensures we already handled root package dependency requests,
                    // and therefore should not need repairs.
                    if !package.package.kind.isRoot {
                        self.recordTraits(package.enabledTraits, for: package.package.identity)
                    }
                    if let incompats = self.incompatibilities[package] {
                        if !incompats.contains(incompatibility) {
                            self.incompatibilities[package]!.append(incompatibility)
                        }
                    } else {
                        self.incompatibilities[package] = [incompatibility]
                    }
                }
            }
        }

        /// Records a request for a package's traits that may not come with a dependency on it.
        func requestTraits(_ request: PackageContainerConstraint) {
            guard !request.package.kind.isRoot else { return }
            self.lock.withLock {
                self.recordTraits(request.enabledTraits, for: request.package.identity)
            }
        }

        /// Callers must already hold `lock`.
        private func recordTraits(_ traits: EnabledTraits, for identity: PackageIdentity) {
            // If a decision has already been made for this package but a change in enabled traits
            // is detected, flag it so the resolver can repair the shape of the package graph below
            // it (if applicable due to trait-guarded dependencies).
            if self.traitRequests.record(traits, for: identity) {
                self.decisionsToRepair.formUnion(self.solution.decisions(for: identity))
            }
        }

        /// Find all incompatibilities containing a positive term for a given package.
        func positiveIncompatibilities(for node: DependencyResolutionNode) -> [Incompatibility]? {
            self.lock.withLock {
                guard let all = self.incompatibilities[node] else {
                    return nil
                }
                return all.filter {
                    $0.terms.first { $0.node == node }!.isPositive
                }
            }
        }

        /// Returns this package's true, unified enabled traits, as accumulated from every
        /// incompatibility seen so far (i.e. as new levels in the package dependency graph are
        /// discovered and loaded).
        func enabledTraits(for node: DependencyResolutionNode) -> EnabledTraits {
            self.lock.withLock {
                self.traitRequests.traits(for: node.package.identity)
            }
        }

        func decide(_ node: DependencyResolutionNode, at version: Version) {
            // Determine if this node is a part of the multiple major versions set, and
            // if it should be treated as such.
            let term = Term(node, .exact(version))

            self.lock.withLock {
                // TODO bp: remove debug prints
                MultiMajorVersions.log("[MultiMajor][DEBUG] State.decide: \(node) at \(version); existing=\(String(describing: self.solution.decisions[node])); assignmentsForNode=\(self.solution.assignments.filter { $0.term.node == node }.map { "\($0.isDecision ? "decision" : "derivation") \($0.term.requirement)" })")
                assert(term.isValidDecision(
                    for: self.solution,
                    flaggedMultipleMajorVersionPackages: self.multipleMajorVersionPackages
                ))
                self.solution.decide(node, at: version)
            }
        }

        func derive(_ term: Term, cause: Incompatibility) {
            self.lock.withLock {
                let existing = self.solution._positive[term.node]
                // Legacy approach, disabled in every mode: flagging a package as "requested at two majors" is what
                // used to switch on the union/bypass machinery. Majors are now separated up front by
                // `scopedToHighestMajor`, and leaving this on would let a major conflict slip through in default mode.
//                self.flagIfMultipleMajorVersions(existing: self.solution._positive[term.node], incoming: term)
                self.solution.derive(term, cause: cause)
                // TODO bp: remove debug prints
                // Shows how each package's positive requirement evolves, to find where a major's requirement is lost.
                if existing != nil || self.multipleMajorVersionPackages[term.node.package] != nil {
                    MultiMajorVersions.log("[MultiMajor][DEBUG] derive: \(term.node) incoming=\(term.requirement) positive=\(term.isPositive) existing=\(existing.map { "\($0.requirement)" } ?? "nil") after=\(self.solution._positive[term.node].map { "\($0.requirement)" } ?? "nil") flagged=\(self.multipleMajorVersionPackages[term.node.package]?.sorted() ?? [])")
                }
            }
        }

        /// If `incoming` and the positive term already on record for its node (if any) are each
        /// confined to a single, but different, major version, records both majors as having been
        /// requested simultaneously for that package. Must be called while holding `self.lock`.
        private func flagIfMultipleMajorVersions(existing: Term?, incoming: Term) {
            guard let existing, existing.isPositive, incoming.isPositive,
                  let existingMajor = existing.requirement.singleMajorVersion,
                  let incomingMajor = incoming.requirement.singleMajorVersion,
                  existingMajor != incomingMajor
            else {
                return
            }

            let alreadyFlagged = self.multipleMajorVersionPackages[incoming.node.package]?.isSuperset(of: [existingMajor, incomingMajor]) ?? false
            self.multipleMajorVersionPackages[incoming.node.package, default: []].formUnion([existingMajor, incomingMajor])
            if !alreadyFlagged {
                MultiMajorVersions.log("[MultiMajor][1-Resolution] flagged '\(incoming.node.package.identity)': majors \(self.multipleMajorVersionPackages[incoming.node.package]!.sorted()) were requested at the same time")
            }
        }

        /// The solution's undecided terms, minus the plain (unscoped) node of any package flagged for multiple
        /// major versions once every flagged major's scoped node (`pkg@N`) has a decision. The plain node is
        /// never decided itself; it is only a stand-in for its scoped nodes. Derived on demand rather than
        /// stored so that backtracking, and the flagged set growing later, stay correct.
        var undecided: [Term] {
            self.lock.withLock {
                self.solution.undecided.filter { term in
                    guard let majors = self.multipleMajorVersionPackages[term.node.package], !majors.isEmpty else {
                        return true
                    }
                    return !majors.allSatisfy { self.solution.decisions[term.node.scoped(toMajor: $0)] != nil }
                }
            }
        }

        func backtrack(toDecisionLevel: Int) {
            self.lock.withLock {
                self.solution.backtrack(toDecisionLevel: toDecisionLevel)
            }
        }
    }

    /// `Package.resolved` representation.
    private let resolvedPackages: ResolvedPackagesStore.ResolvedPackages

    /// The container provider used to load package containers.
    private let provider: ContainerProvider

    /// Reference to the package container provider.
    private let packageContainerProvider: PackageContainerProvider

    /// Should resolver prefetch the containers.
    private let prefetchBasedOnResolvedFile: Bool

    /// Fallback set of packages to prefetch when `resolvedPackages` is empty.
    private let prefetchPackages: [PackageReference]

    /// Update containers while fetching them.
    private let skipDependenciesUpdates: Bool

    /// Resolver delegate
    private let delegate: DependencyResolverDelegate?

    @available(*,
        deprecated,
        renamed: "init(provider:resolvedPackages:skipDependenciesUpdates:prefetchBasedOnResolvedFile:observabilityScope:delegate:)",
        message: "Renamed for consistency with the actual name of the feature"
    )
    @_disfavoredOverload
    public init(
        provider: PackageContainerProvider,
        pins: ResolvedPackagesStore.ResolvedPackages = [:],
        skipDependenciesUpdates: Bool = false,
        prefetchBasedOnResolvedFile: Bool = false,
        observabilityScope: ObservabilityScope,
        delegate: DependencyResolverDelegate? = nil
    ) {
        self.init(
            provider: provider,
            resolvedPackages: pins,
            skipDependenciesUpdates: skipDependenciesUpdates,
            prefetchBasedOnResolvedFile: prefetchBasedOnResolvedFile,
            observabilityScope: observabilityScope,
            delegate: delegate
        )
    }

    public init(
        provider: PackageContainerProvider,
        resolvedPackages: ResolvedPackagesStore.ResolvedPackages = [:],
        prefetchPackages: [PackageReference] = [],
        prefetchedContainers: [PackageReference: any PackageContainer] = [:],
        skipDependenciesUpdates: Bool = false,
        skipUpdateForResolvedPackages: Bool = false,
        prefetchBasedOnResolvedFile: Bool = false,
        observabilityScope: ObservabilityScope,
        delegate: DependencyResolverDelegate? = nil
    ) {
        self.packageContainerProvider = provider
        self.resolvedPackages = resolvedPackages
        self.prefetchPackages = prefetchPackages
        self.skipDependenciesUpdates = skipDependenciesUpdates
        self.prefetchBasedOnResolvedFile = prefetchBasedOnResolvedFile
        self.provider = ContainerProvider(
            provider: self.packageContainerProvider,
            skipUpdate: self.skipDependenciesUpdates,
            skipUpdateForResolvedPackages: skipUpdateForResolvedPackages,
            resolvedPackages: self.resolvedPackages,
            prefetchedContainers: prefetchedContainers,
            observabilityScope: observabilityScope
        )
        self.delegate = delegate
    }

    public struct ResolutionResult {
        public var bindings: [DependencyResolverBinding]
        public var multipleMajorVersionPackages: [PackageReference: Set<Version>]

        public init(bindings: [DependencyResolverBinding], multipleMajorVersionPackages: [PackageReference: Set<Version>]) {
            self.bindings = bindings
            self.multipleMajorVersionPackages = multipleMajorVersionPackages
        }

        public init() {
            self.bindings = []
            self.multipleMajorVersionPackages = [:]
        }

        public func majorVersionForIdentity(_ pkg: PackageReference) -> Version? {
            let baseIdentity = pkg.identityWithoutMajor()
            guard let versions = self.multipleMajorVersionPackages[pkg.identityWithoutMajor()] else {
                return nil
            }

            for version in versions {
                let possibleMatch = baseIdentity.scoped(toMajor: version.major)
                if possibleMatch == pkg {
                    return version
                }
            }

            return nil
        }
    }

    /// Execute the resolution algorithm to find a valid assignment of versions.
//    public func solve(constraints: [Constraint]) async -> Result<[DependencyResolverBinding], Error> {
    public func solve(constraints: [Constraint]) async -> Result<ResolutionResult, Error> {
        // the graph resolution root
        let root: DependencyResolutionNode
        if constraints.count == 1, let constraint = constraints.first, constraint.package.kind.isRoot {
            // root level package, use it as our resolution root
            root = .root(package: constraint.package, enabledTraits: constraint.enabledTraits)
        } else {
            // more complex setup requires a synthesized root
            root = .root(
                package: .root(
                    identity: .plain("<synthesized-root>"),
                    path: .root
                ),
                enabledTraits: ["default"]
            )
        }

        do {
            let (bindings, state) = try await self.solve(root: root, constraints: constraints)
            // TODO bp: amend the multiple major version number mapping to now also store the exact
            // version for which this has resolved to.

            // also note that the package identity here has been changed with the appended package version
            // so we must search against the same root package id
            // With edge scoping on (see `scopedToHighestMajor`) there is no flagged set: every major-bucketed
            // dependency was already rewritten to its `pkg@M` identity, so treat any scoped binding as a major-version
            // package. The workspace uses this to check packages out per major and to tolerate the scoped identities.
//            let resolvedMajorVersions = bindings.filter({ state.multipleMajorVersionPackages[$0.package.identityWithoutMajor()] != nil }).reduce(into: [PackageReference: Set<Version>]()) { multiMajors, binding in
            let scopedVersions = bindings.filter({
                PackageContainerConstraint.scopesToHighestMajor
                    ? $0.package.identity != $0.package.identity.withoutMajor()
                    : state.multipleMajorVersionPackages[$0.package.identityWithoutMajor()] != nil
            }).reduce(into: [PackageReference: Set<Version>]()) { multiMajors, binding in
                if case let .version(version) = binding.boundVersion {
                    multiMajors[binding.package.identityWithoutMajor(), default: []].insert(version)
                }
            }

            // Every versioned dependency is scoped to `pkg@M` for the solver's benefit, but only a package that actually
            // resolved to two or more distinct majors is a multiple-major-version package. Narrow the result to those...
            let resolvedMajorVersions: [PackageReference: Set<Version>] = PackageContainerConstraint.scopesToHighestMajor
                ? scopedVersions.filter { Set($0.value.map(\.major)).count > 1 }
                : scopedVersions

            // ...and give every other scoped binding its plain identity back, so pins, checkouts and workspace state treat
            // it as an ordinary package. Scoped identities then outlive the solver only for flagged packages.
            let normalizedBindings: [DependencyResolverBinding] = !PackageContainerConstraint.scopesToHighestMajor
                ? bindings
                : bindings.map { binding in
                    let isScoped = binding.package.identity != binding.package.identity.withoutMajor()
                    guard isScoped, resolvedMajorVersions[binding.package.identityWithoutMajor()] == nil else {
                        return binding
                    }
                    return DependencyResolverBinding(
                        package: binding.package.identityWithoutMajor(),
                        boundVersion: binding.boundVersion,
                        products: binding.products,
                        traits: binding.traits
                    )
                }

//            let result = ResolutionResult(bindings: bindings, multipleMajorVersionPackages: resolvedMajorVersions)
            let result = ResolutionResult(bindings: normalizedBindings, multipleMajorVersionPackages: resolvedMajorVersions)

//            return .success(bindings)
            return .success(result)
        } catch {
            // If version solving failing, build the user-facing diagnostic.
            if let pubGrubError = error as? PubGrubError, let rootCause = pubGrubError.rootCause, let incompatibilities = pubGrubError.incompatibilities {
                do {
                    var builder = DiagnosticReportBuilder(
                        root: root,
                        incompatibilities: incompatibilities,
                        provider: self.provider
                    )
                    let diagnostic = try await builder.makeErrorReport(for: rootCause)
                    return .failure(PubGrubError.unresolvable(diagnostic))
                } catch {
                    // failed to construct the report, will report the original error
                    return .failure(error)
                }
            }
            return .failure(error)
        }
    }

    /// Find a set of dependencies that fit the given constraints. If dependency
    /// resolution is unable to provide a result, an error is thrown.
    /// - Warning: It is expected that the root package reference has been set  before this is called.
    internal func solve(
        root: DependencyResolutionNode,
        constraints: [Constraint],
        traitRequests: TraitRequests = TraitRequests()
    ) async throws -> (bindings: [DependencyResolverBinding], state: State) {
        // first process inputs
        let inputs = try await self.processInputs(root: root, with: constraints, traitRequests: traitRequests)

        // Promote workspace-prefetched containers, filtering out overridden packages.
        self.provider.promoteWarmContainers(excluding: inputs.overriddenPackages.keys)

        // Prefetch the containers if prefetching is enabled.
        if self.prefetchBasedOnResolvedFile {
            // We avoid prefetching packages that are overridden since
            // otherwise we'll end up creating a repository container
            // for them.
            var prefetchSet = self.resolvedPackages.values
                .map(\.packageRef)
                .filter { !inputs.overriddenPackages.keys.contains($0) }

            // Empty during `swift package update` (pins cleared to force
            // re-resolution) or fresh checkout (no Package.resolved yet).
            // Fall back to packages the Workspace read from disk.
            if prefetchSet.isEmpty {
                prefetchSet = self.prefetchPackages
                    .filter { !inputs.overriddenPackages.keys.contains($0) }
            }
            self.provider.prefetch(containers: prefetchSet)
        }

        let state = State(root: root, overriddenPackages: inputs.overriddenPackages, traitRequests: traitRequests)

        // Decide root at v1.
        state.decide(state.root, at: "1.0.0")

        // Add the root incompatibility.
        state.addIncompatibility(Incompatibility(terms: [Term(not: root, .exact("1.0.0"))], cause: .root), at: .topLevel)

        // Add inputs root incompatibilities.
        for incompatibility in inputs.rootIncompatibilities {
            state.addIncompatibility(incompatibility, at: .topLevel)
        }

        try await self.run(state: state)

        // A package can ask an overridden package for traits it wasn't expanded with. Resolve again
        // with every request seen so far.
        if traitRequests.isOutgrown {
            return try await self.solve(root: root, constraints: constraints, traitRequests: traitRequests)
        }

        let decisions = state.solution.assignments.filter(\.isDecision)
        var flattenedAssignments: [PackageReference: (binding: BoundVersion, products: ProductFilter, traits: Set<String>)] = [:]
        for assignment in decisions {
            if assignment.term.node == state.root {
                continue
            }
            let boundVersion: BoundVersion
            switch assignment.term.requirement {
            case .exact(let version):
                boundVersion = .version(version)
            case .range, .any, .empty, .ranges:
                throw InternalError("unexpected requirement value for assignment \(assignment.term)")
            }

            let products = assignment.term.node.productFilter
            let container = try await withCheckedThrowingContinuation { continuation in
                self.provider.getContainer(
                    for: assignment.term.node.package,
                    completion: {
                        continuation.resume(with: $0)
                    }
                )
            }
            let updatePackage = try await container.underlying.loadPackageReference(at: boundVersion)
            let updatedTraits = try await container.underlying.loadPackageTraits(at: boundVersion).map(\.name)

            if var existing = flattenedAssignments[updatePackage] {
                guard existing.binding == boundVersion else {
                    throw InternalError("Two products in one package resolved to different versions: \(existing.products)@\(existing.binding) vs \(products)@\(boundVersion)")
                }
                existing.products.formUnion(products)
                flattenedAssignments[updatePackage] = existing
            } else {
                flattenedAssignments[updatePackage] = (
                    binding: boundVersion,
                    products: products,
                    traits: Set(updatedTraits)
                )
            }
        }
        var finalAssignments: [DependencyResolverBinding]
            = flattenedAssignments.keys.sorted(by: { $0.deprecatedName < $1.deprecatedName }).map { package in
                let details = flattenedAssignments[package]!
                return .init(
                    package: package,
                    boundVersion: details.binding,
                    products: details.products,
                    traits: details.traits
                )
            }

        // Add overridden packages to the result.
        for (package, override) in state.overriddenPackages {
            let container = try await withCheckedThrowingContinuation { continuation in
                self.provider.getContainer(for: package, completion: {
                    continuation.resume(with: $0)
                })
            }
            let updatePackage = try await container.underlying.loadPackageReference(at: override.version)
            let updatedTraits = try await container.underlying.loadPackageTraits(at: override.version).map(\.name)
            finalAssignments.append(.init(
                    package: updatePackage,
                    boundVersion: override.version,
                    products: override.products,
                    traits: Set(updatedTraits)
            ))
        }

        self.delegate?.solved(result: finalAssignments)

        return (finalAssignments, state)
    }

    private func processInputs(
        root: DependencyResolutionNode,
        with constraints: [Constraint],
        traitRequests: TraitRequests
    ) async throws -> (
        overriddenPackages: [PackageReference: (version: BoundVersion, products: ProductFilter)],
        rootIncompatibilities: [Incompatibility]
    ) {
        // The list of constraints that we'll be working with. We start with the input constraints
        // and process them in two phases. The first phase finds all unversioned constraints and
        // the second phase discovers all branch-based constraints.
        var constraints = OrderedCollections.OrderedSet(constraints)

        // The list of packages that are overridden in the graph. A local package reference will
        // always override any other kind of package reference and branch-based reference will override
        // version-based reference.
        var overriddenPackages: [PackageReference: (version: BoundVersion, products: ProductFilter)] = [:]

        // The list of version-based references reachable via local and branch-based references.
        // These are added as top-level incompatibilities since they always need to be satisfied.
        // Some of these might be overridden as we discover local and branch-based references.
        var versionBasedDependencies = OrderedCollections.OrderedDictionary<DependencyResolutionNode, [VersionBasedConstraint]>()

        // Expand each overridden package with every parent's request for its traits, not just the
        // first request to reach it.
        traitRequests.startPass()
        for constraint in constraints {
            traitRequests.record(constraint)
        }

        // Process unversioned constraints in first phase. We go through all of the unversioned packages
        // and collect them and their dependencies. This gives us the complete list of unversioned
        // packages in the graph since unversioned packages can only be referred by other
        // unversioned packages.
        while let constraint = constraints.first(where: { $0.requirement == .unversioned }) {
            constraints.remove(constraint)

            // Mark the package as overridden.
            if var existing = overriddenPackages[constraint.package] {
                guard existing.version == .unversioned else {
                    throw InternalError("Overridden package is not unversioned: \(constraint.package)@\(existing.version)")
                }
                existing.products.formUnion(constraint.products)
                overriddenPackages[constraint.package] = existing
            } else {
                overriddenPackages[constraint.package] = (version: .unversioned, products: constraint.products)
            }

            let traits = constraint.package.kind.isRoot ?
                constraint.enabledTraits :
                traitRequests.expansionTraits(for: constraint.package.identity)
            for node in constraint.nodes() {
                // Process dependencies of this package.
                //
                // We collect all version-based dependencies in a separate structure so they can
                // be process at the end. This allows us to override them when there is a non-version
                // based (unversioned/branch-based) constraint present in the graph.
                let container = try await withCheckedThrowingContinuation { continuation in
                    self.provider.getContainer(
                        for: node.package,
                        completion: {
                            continuation.resume(with: $0)
                        }
                    )
                }

                for request in try await container.underlying.getDependencyTraitRequests(at: .unversioned, traits) {
                    traitRequests.record(request)
                }
                for dependency in try await container.underlying
                    .getUnversionedDependencies(productFilter: node.productFilter, traits)
                {
                    // Covers containers that don't implement `getDependencyTraitRequests`.
                    traitRequests.record(dependency)
                    if let versionedBasedConstraints = VersionBasedConstraint.constraints(dependency) {
                        for constraint in versionedBasedConstraints {
                            versionBasedDependencies[node, default: []].append(constraint)
                        }
                    } else if !overriddenPackages.keys.contains(dependency.package) {
                        // Add the constraint if its not already present. This will ensure we don't
                        // end up looping infinitely due to a cycle (which are diagnosed separately).
                        constraints.append(dependency)
                    }
                }
            }
        }

        // Process revision-based constraints in the second phase. Here we do the similar processing
        // as the first phase but we also ignore the constraints that are overridden due to
        // presence of unversioned constraints.
        while let constraint = constraints.first(where: { $0.requirement.isRevision }) {
            guard case .revision(let revision) = constraint.requirement else {
                throw InternalError("Expected revision requirement")
            }
            constraints.remove(constraint)
            let package = constraint.package

            // Check if there is an existing value for this package in the overridden packages.
            switch overriddenPackages[package]?.version {
            case .excluded?, .version?:
                // These values are not possible.
                throw InternalError("Unexpected value for overridden package \(package) in \(overriddenPackages)")
            case .unversioned?:
                // This package is overridden by an unversioned package so we can ignore this constraint.
                continue
            case .revision(let existingRevision, let branch)?:
                // If this branch-based package was encountered before, ensure the references match.
                if (branch ?? existingRevision) != revision {
                    throw PubGrubError.unresolvable("\(package.identity) is required using two different revision-based requirements (\(existingRevision) and \(revision)), which is not supported")
                } else {
                    // Otherwise, continue since we've already processed this constraint. Any cycles will be diagnosed separately.
                    continue
                }
            case nil:
                break
            }

            // Process dependencies of this package, similar to the first phase but branch-based dependencies
            // are not allowed to contain local/unversioned packages.
            let container = try await withCheckedThrowingContinuation { continuation in
                self.provider.getContainer(for: package, completion: {
                    continuation.resume(with: $0)
                })
            }

            // If there is a pin for this revision-based dependency, get
            // the dependencies at the pinned revision instead of using
            // latest commit on that branch. Note that if this revision-based dependency is
            // already a commit, then its pin entry doesn't matter in practice.
            let revisionForDependencies: String
            if case .branch(revision, let pinRevision) = self.resolvedPackages[package.identity]?.state {
                revisionForDependencies = pinRevision

                // Mark the package as overridden with the pinned revision and record the branch as well.
                overriddenPackages[package] = (version: .revision(revisionForDependencies, branch: revision), products: constraint.products)
            } else {
                revisionForDependencies = revision

                // Mark the package as overridden.
                overriddenPackages[package] = (version: .revision(revision), products: constraint.products)
            }

            let traits = traitRequests.expansionTraits(for: package.identity)
            for request in try await container.underlying.getDependencyTraitRequests(at: .revision(revisionForDependencies), traits) {
                traitRequests.record(request)
            }
            for node in constraint.nodes() {
                var unprocessedDependencies = try await container.underlying.getDependencies(
                    at: revisionForDependencies,
                    productFilter: constraint.products,
                    traits
                )
                // Covers containers that don't implement `getDependencyTraitRequests`.
                for dependency in unprocessedDependencies {
                    traitRequests.record(dependency)
                }
                if let sharedRevision = node.revisionLock(revision: revision) {
                    unprocessedDependencies.append(sharedRevision)
                }
                for dependency in unprocessedDependencies {
                    // Resolve a multi-major range to its highest major's scoped package (see `scopedToHighestMajor`).
                    let dependency = dependency.scopedToHighestMajor()
                    switch dependency.requirement {
                    case .versionSet(let req):
                        for node in dependency.nodes() {
                            let versionedBasedConstraint = VersionBasedConstraint(node: node, req: req)
                            versionBasedDependencies[.root(package: constraint.package), default: []].append(versionedBasedConstraint)
                        }
                    case .revision:
                        constraints.append(dependency)
                    case .unversioned:
                        throw DependencyResolverError.revisionDependencyContainsLocalPackage(
                            dependency: package.identity.description,
                            localPackage: dependency.package.identity.description
                        )
                    }
                }
            }
        }

        // At this point, we should be left with only version-based requirements in our constraints
        // list. Add them to our version-based dependency list.
        for constraint in constraints {
            // Resolve a multi-major range to its highest major's scoped package (see `scopedToHighestMajor`).
            let constraint = constraint.scopedToHighestMajor()
            switch constraint.requirement {
            case .versionSet(let req):
                for node in constraint.nodes() {
                    let versionedBasedConstraint = VersionBasedConstraint(node: node, req: req)
                    versionBasedDependencies[root, default: []].append(versionedBasedConstraint)
                }
            case .revision, .unversioned:
                throw InternalError("Unexpected revision/unversioned requirement in the constraints list: \(constraints)")
            }
        }

        // Finally, compute the root incompatibilities (which will be all version-based).
        // note versionBasedDependencies may point to the root package dependencies, or the dependencies of root's non-versioned dependencies
        var rootIncompatibilities: [Incompatibility] = []
        for (node, constraints) in versionBasedDependencies {
            for constraint in constraints {
                if overriddenPackages.keys.contains(constraint.node.package) { continue }
                let incompat = try Incompatibility(
                    Term(root, .exact("1.0.0")),
                    Term(not: constraint.node, constraint.requirement),
                    root: root,
                    cause: .dependency(node: node)
                )
                rootIncompatibilities.append(incompat)
            }
        }

        return (overriddenPackages, rootIncompatibilities)
    }

    /// Perform unit propagation, resolving conflicts if necessary and making
    /// decisions if nothing else is left to be done.
    /// After this method returns `solution` is either populated with a list of
    /// final version assignments or an error is thrown.
    private func run(state: State) async throws {
        var next: [DependencyResolutionNode] = [state.root]

        while !next.isEmpty {
            for nxt in next {
                try self.propagate(state: state, node: nxt)
            }

            // initiate prefetch of known packages that will be used to make the decision on the next step
            self.provider.prefetch(containers: state.undecided.map(\.node.package))

            // Ensure that decisions that need repairing are prioritized.
            if let repairNode = state.decisionsToRepair.popFirst(),
               let version = state.solution.decisions[repairNode] {
                next = [repairNode]
                // Update incompatibilities for this node.
                let container = try self.provider.getCachedContainer(for: repairNode.package)
                let incompatibilities = try await container.incompatibilites(
                    at: version,
                    node: repairNode,
                    overriddenPackages: state.overriddenPackages,
                    root: state.root,
                    enabledTraits: state.enabledTraits(for: repairNode)
                )
                for incompatibility in incompatibilities {
                    state.addIncompatibility(incompatibility, at: .decisionMaking)
                }
                try await self.requestDependencyTraits(of: repairNode, at: version, in: container, state: state)
            } else {
                // If decision making determines that no more decisions are to be
                // made, it returns an empty array to signal that version solving is done.
                next = try await self.makeDecision(state: state)
            }
        }
    }

    /// Perform unit propagation to derive new assignments based on the current
    /// partial solution.
    /// If a conflict is found, the conflicting incompatibility is returned to
    /// resolve the conflict on.
    internal func propagate(state: State, node: DependencyResolutionNode) throws {
        var changed: OrderedCollections.OrderedSet<DependencyResolutionNode> = [node]

        while !changed.isEmpty {
            let package = changed.removeFirst()
            loop: for incompatibility in state.positiveIncompatibilities(for: package)?.reversed() ?? [] {
                let result = self.propagate(state: state, incompatibility: incompatibility)

                switch result {
                case .conflict:
                    let rootCause = try self.resolve(state: state, conflict: incompatibility)
                    let rootCauseResult = self.propagate(state: state, incompatibility: rootCause)

                    guard case .almostSatisfied(let pkg) = rootCauseResult else {
                        throw InternalError("""
                        Expected root cause \(rootCause) to almost satisfy the \
                        current partial solution:
                        \(state.solution.assignments.map { " * \($0.description)" }.joined(separator: "\n"))\n
                        """)
                    }

                    changed.removeAll(keepingCapacity: false)
                    changed.append(pkg)

                    break loop
                case .almostSatisfied(let package):
                    changed.append(package)
                case .none:
                    break
                }
            }
        }
    }

    private func propagate(state: State, incompatibility: Incompatibility) -> PropagationResult {
        var unsatisfied: Term?

        for term in incompatibility.terms {
            let relation = state.solution.relation(with: term)

            if relation == .disjoint {
                return .none
            } else if relation == .overlap {
                if unsatisfied != nil {
                    return .none
                }
                unsatisfied = term
            }
        }

        // We have a conflict if all the terms of the incompatibility were satisfied.
        guard let unsatisfiedTerm = unsatisfied else {
            return .conflict
        }


        state.derive(unsatisfiedTerm.inverse, cause: incompatibility)
        self.delegate?.derived(term: unsatisfiedTerm.inverse)
        return .almostSatisfied(node: unsatisfiedTerm.node)
    }

    // Based on:
    // https://github.com/dart-lang/pub/tree/master/doc/solver.md#conflict-resolution               //ignore-unacceptable-language
    // https://github.com/dart-lang/pub/blob/master/lib/src/solver/version_solver.dart#L201         //ignore-unacceptable-language
    internal func resolve(state: State, conflict: Incompatibility) throws -> Incompatibility {
        self.delegate?.conflict(conflict: conflict)

        var incompatibility = conflict
        var createdIncompatibility = false

        // rdar://93335995
        // hard protection from infinite loops
        let maxIterations = 1000
        var iterations = 0

        while !isCompleteFailure(incompatibility, root: state.root) {
            var mostRecentTerm: Term?
            var mostRecentSatisfier: Assignment?
            var difference: Term?
            var previousSatisfierLevel = 0

            for term in incompatibility.terms {
                let satisfier = try state.solution.satisfier(
                    for: term,
                    flaggedMultipleMajorVersionPackages: state.multipleMajorVersionPackages
                )

                if let _mostRecentSatisfier = mostRecentSatisfier {
                    let mostRecentSatisfierIdx = state.solution.assignments.firstIndex(of: _mostRecentSatisfier)!
                    let satisfierIdx = state.solution.assignments.firstIndex(of: satisfier)!

                    if mostRecentSatisfierIdx < satisfierIdx {
                        previousSatisfierLevel = max(previousSatisfierLevel, _mostRecentSatisfier.decisionLevel)
                        mostRecentTerm = term
                        mostRecentSatisfier = satisfier
                        difference = nil
                    } else {
                        previousSatisfierLevel = max(previousSatisfierLevel, satisfier.decisionLevel)
                    }
                } else {
                    mostRecentTerm = term
                    mostRecentSatisfier = satisfier
                }

                if mostRecentTerm == term {
                    difference = mostRecentSatisfier?.term.difference(with: term)
                    if let difference {
                        previousSatisfierLevel = max(
                            previousSatisfierLevel,
                            try state.solution.satisfier(
                                for: difference.inverse,
                                flaggedMultipleMajorVersionPackages: state.multipleMajorVersionPackages
                            ).decisionLevel
                        )
                    }
                }
            }

            guard let _mostRecentSatisfier = mostRecentSatisfier else {
                throw InternalError("mostRecentSatisfier not set")
            }

            if previousSatisfierLevel < _mostRecentSatisfier.decisionLevel || _mostRecentSatisfier.cause == nil {
                state.backtrack(toDecisionLevel: previousSatisfierLevel)
                if createdIncompatibility {
                    state.addIncompatibility(incompatibility, at: .conflictResolution)
                }
                return incompatibility
            }

            let priorCause = _mostRecentSatisfier.cause!

            var newTerms = Array(incompatibility.terms.filter { $0 != mostRecentTerm })
            newTerms += priorCause.terms.filter { $0.node != _mostRecentSatisfier.term.node }

            if let _difference = difference {
                // rdar://93335995
                // do not add the exact inverse of a requirement as it can lead to endless loops
                if _difference.inverse != mostRecentTerm {
                    newTerms.append(_difference.inverse)
                }
            }

            incompatibility = try Incompatibility(
                OrderedCollections.OrderedSet(newTerms),
                root: state.root,
                cause: .conflict(cause: .init(conflict: incompatibility, other: priorCause))
            )
            createdIncompatibility = true

            if let mostRecentTerm {
                if let difference {
                    self.delegate?.partiallySatisfied(term: mostRecentTerm, by: _mostRecentSatisfier, incompatibility: incompatibility, difference: difference)
                } else {
                    self.delegate?.satisfied(term: mostRecentTerm, by: _mostRecentSatisfier, incompatibility: incompatibility)
                }
            }

            // rdar://93335995
            // hard protection from infinite loops
            iterations = iterations + 1
            if iterations >= maxIterations {
                break
            }
        }

        self.delegate?.failedToResolve(incompatibility: incompatibility)
        throw PubGrubError._unresolvable(incompatibility, state.incompatibilities)
    }

    /// Does a given incompatibility specify that version solving has entirely
    /// failed, meaning this incompatibility is either empty or only for the root
    /// package.
    private func isCompleteFailure(_ incompatibility: Incompatibility, root: DependencyResolutionNode) -> Bool {
        incompatibility.terms.isEmpty || (incompatibility.terms.count == 1 && incompatibility.terms.first?.node == root)
    }

    private func computeCounts(
        for terms: [Term]
    ) async throws -> [Term: Int] {
        if terms.isEmpty {
            return [:]
        }
        return try await withThrowingTaskGroup(of: (Term, Int).self) { group in
            for term in terms {
                group.addTask {
                    let container = try await withCheckedThrowingContinuation { continuation in
                        self.provider.getContainer(for: term.node.package, completion: {
                            continuation.resume(with: $0)
                        })
                    }
                    return try await (term, container.versionCount(term.requirement))
                }
            }

            return try await group.reduce(into: [:]) { partialResult, termCount in
                partialResult[termCount.0] = termCount.1
            }
        }
    }

    internal func makeDecision(
        state: State
    ) async throws -> [DependencyResolutionNode] {
        // If there are no more undecided terms, version solving is complete.
        let undecided = state.undecided
        // TODO bp: remove debug prints
        MultiMajorVersions.log("[MultiMajor][DEBUG] makeDecision: undecided=\(undecided.map { "\($0.node.package.identity) \($0.requirement)" }) decided=\(state.solution.decisions.map { "\($0.key.package.identity)=\($0.value)" }.sorted()) flagged=\(state.multipleMajorVersionPackages.map { "\($0.key.identity)=\($0.value.sorted())" })")
        guard !undecided.isEmpty else {
//            return nil
            return []
        }

        // Prefer packages with least number of versions that fit the current requirements so we
        // get conflicts (if any) sooner.
        let start = DispatchTime.now()
        let counts = try await self.computeCounts(for: undecided)
        // forced unwraps safe since we are testing for count and errors above
        var pkgTerm = undecided.min {
            // Prefer packages that don't allow pre-release versions
            // to allow propagation logic to find dependencies that
            // limit the range before making any decisions. This means
            // that we'd always prefer release versions.
            if $0.supportsPrereleases != $1.supportsPrereleases {
                return !$0.supportsPrereleases
            }

            return counts[$0]! < counts[$1]!
        }!
        self.delegate?.willResolve(term: pkgTerm)
        // at this point the container is cached
        let container = try self.provider.getCachedContainer(for: pkgTerm.node.package)

        // Get the best available version for this package.
        // Determine which "term" to use, depending on whether this package
        // is flagged for multiple major versions
        var pkgTerms: [Term] = []
        if let versions = state.multipleMajorVersionPackages[pkgTerm.node.package], !versions.isEmpty {
            // Sorted so the order majors are decided in is deterministic (a Set's iteration order isn't).
//            for ver in versions {
            for ver in versions.sorted() {
                pkgTerms.append(pkgTerm.scoped(toMajor: ver))
            }
            // TODO bp: remove debug prints
            MultiMajorVersions.log("[MultiMajor][DEBUG] makeDecision: flagged pkgTerm=\(pkgTerm.node.package.identity) \(pkgTerm.requirement) scoped terms=\(pkgTerms.map { "\($0.node.package.identity) \($0.requirement)" })")
        }

        if !pkgTerms.isEmpty {
            var nodes: [DependencyResolutionNode] = []
            for term in pkgTerms {
                // A flagged major whose scoped requirement is empty can never be decided, and `State.undecided` only
                // treats the plain node as satisfied once every flagged major is decided, so continuing would spin
                // forever. Fail loudly instead. (Typically the plain term's requirement lost that major's range.)
                if term.requirement == .empty {
                    throw InternalError("[MultiMajor] '\(pkgTerm.node.package.identity)' is flagged for majors \((state.multipleMajorVersionPackages[pkgTerm.node.package] ?? []).sorted()), but the requirement for '\(term.node.package.identity)' is empty (the plain term's requirement is \(pkgTerm.requirement)); no requirement for that major was retained")
                }
                // A scoped node can compare equal to one that's already decided (e.g. `.root(pkg@1)` vs
                // `.empty(pkg@1)`, which share `specificProduct == nil`), so don't decide it twice.
                if state.solution.decisions[term.node] != nil {
                    nodes.append(term.node)
                    continue
                }
                nodes.append(try await makeDecisionForTerm(term))
            }

            // The plain (unscoped) node is intentionally not decided any more; `State.undecided` treats it as
            // covered once all of its scoped nodes are decided.
//            // Retire the plain (unscoped) node too, so it doesn't stick around in `undecided`
//            // forever and cause `makeDecision` to keep re-entering this branch for it. Use
//            // whichever major actually got decided, if any - some majors may have hit a conflict
//            // above and been left undecided.
//            if let decidedVersion = nodes.lazy.compactMap({ state.solution.decisions[$0] }).first {
//                state.decide(pkgTerm.node, at: decidedVersion)
//                nodes.append(pkgTerm.node)
//            }

            return nodes
        } else {
            return [try await makeDecisionForTerm(pkgTerm)]
        }

        func makeDecisionForTerm(_ term: Term) async throws -> DependencyResolutionNode {
            // TODO bp: remove debug prints
            MultiMajorVersions.log("[MultiMajor][DEBUG] decide-attempt: \(term.node.package.identity) requirement=\(term.requirement) node=\(term.node)")
            let debugBest = try await container.getBestAvailableVersion(for: term, flaggedMultipleMajorVersions: state.multipleMajorVersionPackages)
            MultiMajorVersions.log("[MultiMajor][DEBUG]   best version: \(String(describing: debugBest))")
            guard let version = debugBest else {
                state.addIncompatibility(try Incompatibility(term, root: state.root, cause: .noAvailableVersion), at: .decisionMaking)
                return term.node
            }

            // Add all of this version's dependencies as incompatibilities.
            let depIncompatibilities = try await container.incompatibilites(
                at: version,
                node: term.node,
                overriddenPackages: state.overriddenPackages,
                root: state.root,
                enabledTraits: state.enabledTraits(for: term.node)
            )

            var haveConflict = false
            for incompatibility in depIncompatibilities {
                // Add the incompatibility to our partial solution.
                state.addIncompatibility(incompatibility, at: .decisionMaking)

                // Check if this incompatibility will satisfy the solution.
                haveConflict = haveConflict || incompatibility.terms.allSatisfy {
                    // We only need to check if the terms other than this package
                    // are satisfied because we _know_ that the terms matching
                    // this package will be satisfied if we make this version
                    // as a decision.
                    $0.node == term.node || state.solution.satisfies($0)
                }
            }

            // TODO bp: remove debug prints
            MultiMajorVersions.log("[MultiMajor][DEBUG]   haveConflict=\(haveConflict) alreadyDecided=\(state.solution.decisions[term.node] != nil)")
            // Decide this version if there was no conflict with its dependencies.
            if !haveConflict {
                self.delegate?.didResolve(term: term, version: version, duration: start.distance(to: .now()))
                state.decide(term.node, at: version)
                try await self.requestDependencyTraits(of: pkgTerm.node, at: version, in: container, state: state)
                if term.node.package.identity != term.node.package.identity.withoutMajor() {
                    MultiMajorVersions.log("[MultiMajor][1-Resolution] decided '\(term.node.package.identity)' -> \(version)")
                }
            }

            return term.node
        }
    }

    /// Records the traits a decided package asks of every dependency it declares, including the
    /// overridden ones and the ones it doesn't use, none of which reach its incompatibilities.
    private func requestDependencyTraits(
        of node: DependencyResolutionNode,
        at version: Version,
        in container: PubGrubPackageContainer,
        state: State
    ) async throws {
        let requests = try await container.underlying.getDependencyTraitRequests(
            at: .version(version),
            state.enabledTraits(for: node)
        )
        for request in requests {
            state.requestTraits(request)
        }
    }
}

internal enum LogLocation: String {
    case topLevel = "top level"
    case unitPropagation = "unit propagation"
    case decisionMaking = "decision making"
    case conflictResolution = "conflict resolution"
}

public extension PubGrubDependencyResolver {
    enum PubGrubError: Swift.Error, CustomStringConvertible {
        case _unresolvable(Incompatibility, [DependencyResolutionNode: [Incompatibility]])
        case unresolvable(String)

        public var description: String {
            switch self {
            case ._unresolvable(let rootCause, _):
                rootCause.description
            case .unresolvable(let error):
                error
            }
        }

        var rootCause: Incompatibility? {
            switch self {
            case ._unresolvable(let rootCause, _):
                rootCause
            case .unresolvable:
                nil
            }
        }

        var incompatibilities: [DependencyResolutionNode: [Incompatibility]]? {
            switch self {
            case ._unresolvable(_, let incompatibilities):
                incompatibilities
            case .unresolvable:
                nil
            }
        }
    }
}

extension PubGrubDependencyResolver {
    private struct VersionBasedConstraint {
        let node: DependencyResolutionNode
        let requirement: VersionSetSpecifier

        init(node: DependencyResolutionNode, req: VersionSetSpecifier) {
            self.node = node
            self.requirement = req
        }

        internal static func constraints(_ constraint: Constraint) -> [VersionBasedConstraint]? {
            // Resolve a multi-major range to its highest major's scoped package (see `scopedToHighestMajor`).
            let constraint = constraint.scopedToHighestMajor()
            // `return` is explicit now that the body is more than a single switch expression.
            return switch constraint.requirement {
            case .versionSet(let req):
                constraint.nodes().map { VersionBasedConstraint(node: $0, req: req) }
            case .revision:
                nil
            case .unversioned:
                nil
            }
        }
    }
}

private enum PropagationResult {
    case conflict
    case almostSatisfied(node: DependencyResolutionNode)
    case none
}

private extension PackageRequirement {
    var isRevision: Bool {
        switch self {
        case .versionSet, .unversioned:
            false
        case .revision:
            true
        }
    }
}

extension PackageReference {
    public func scoped(toMajor major: Int) -> PackageReference {
        PackageReference(identity: .plain("\(self.identity)@\(major)"), kind: self.kind, name: self.deprecatedName)
    }

    public func identityWithoutMajor() -> PackageReference {
        // Without the multiple-major-versions prototype there are no major-scoped identities to strip.
        guard MultiMajorVersions.isEnabled else { return self }
        if let genericId = self.identity.description.components(separatedBy: "@").first
        {
            let packageId = PackageIdentity.plain(genericId)
            return PackageReference(identity: packageId, kind: self.kind, name: self.deprecatedName)
        }

        return self
    }
}

extension PackageIdentity {
    public func withoutMajor() -> PackageIdentity {
        // Without the multiple-major-versions prototype there are no major-scoped identities to strip.
        guard MultiMajorVersions.isEnabled else { return self }
        if let genericId = self.description.components(separatedBy: "@").first
        {
            return PackageIdentity.plain(genericId)
        }

        return self
    }

    public func getMajor() -> String {
        guard MultiMajorVersions.isEnabled else { return "" }
        let parts = self.description.components(separatedBy: "@")
        if parts.count == 2 {
            return parts[1]
        }
        return ""
    }
}

extension DependencyResolutionNode {
    func scoped(toMajor major: Int) -> DependencyResolutionNode {
        switch self {
        case .empty:
            return .empty(package: self.package.scoped(toMajor: major))
        case .product(let product, _, let enabledTraits):
            return .product(product, package: self.package.scoped(toMajor: major), enabledTraits: enabledTraits)
        case .root(_, let enabledTraits):
            return .root(package: self.package.scoped(toMajor: major), enabledTraits: enabledTraits)
        }
    }
}

extension Term {
    func scoped(toMajor major: Int) -> Term {
        // `self.requirement` may be the wide union `Term.intersect`'s multiple-major-version
        // fallback produced (e.g. `{1.x, 2.x}`) rather than a clean per-major range. Since that
        // union is exactly the union of the original per-major ranges, intersecting it against
        // "all of major `major`" recovers just this major's slice losslessly.
        let scopedRequirement = self.requirement.intersection(.range(Version(major, 0, 0)..<Version(major + 1, 0, 0)))
        return Term(node: self.node.scoped(toMajor: major), requirement: scopedRequirement, isPositive: self.isPositive)
    }
}

extension PubGrubDependencyResolver {
    /// Every parent's request for each package's traits, unified across the passes of one `solve`.
    ///
    /// Not thread-safe on its own: `State` reads and writes it under its lock, and `processInputs`
    /// runs before any `State` exists.
    final class TraitRequests {
        private var map = EnabledTraitsMap()

        /// The traits this pass expanded each overridden package with.
        private var expanded: [PackageIdentity: EnabledTraits] = [:]

        /// Records a parent's request for a package's traits, returning whether they grew.
        func record(_ traits: EnabledTraits, for identity: PackageIdentity) -> Bool {
            let previous = self.traits(for: identity)
            self.map[identity] = traits
            return !self.traits(for: identity).isSubset(of: previous)
        }

        @discardableResult
        func record(_ request: PackageContainerConstraint) -> Bool {
            guard !request.package.kind.isRoot else { return false }
            return self.record(request.enabledTraits, for: request.package.identity)
        }

        /// The traits to resolve a package with, including an outstanding request for that
        /// package's defaults.
        ///
        /// Reading the map directly hides that request behind any named traits, and a dependency
        /// reachable only through a default trait is then never derived. The request stays an
        /// unexpanded marker because expanding it needs the package's manifest.
        func traits(for identity: PackageIdentity) -> EnabledTraits {
            let named = self.map[identity]
            guard !named.contains("default"),
                  let defaultSetter = self.map[defaultSettersFor: identity]?.first
            else {
                return named
            }

            return named.union(EnabledTraits(["default"], setBy: defaultSetter))
        }

        /// The traits to expand an overridden package with, remembered for `isOutgrown`.
        func expansionTraits(for identity: PackageIdentity) -> EnabledTraits {
            let traits = self.traits(for: identity)
            self.expanded[identity] = traits
            return traits
        }

        /// Forgets the previous pass's expansions, keeping every request.
        func startPass() {
            self.expanded = [:]
        }

        /// Whether an overridden package has been asked for traits this pass didn't expand it with.
        var isOutgrown: Bool {
            self.expanded.contains { identity, traits in
                self.traits(for: identity) != traits
            }
        }
    }
}
