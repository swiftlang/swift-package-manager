//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation
import TSCUtility

import struct Basics.AbsolutePath
import struct Basics.Diagnostic
import class Basics.ObservabilitySystem
import struct Basics.SourceControlURL

import class PackageModel.ClangModule
import class PackageModel.Manifest
import struct PackageModel.Platform
import class PackageModel.Product
import struct PackageModel.Resource
import struct PackageModel.ToolsVersion

import struct PackageGraph.ModulesGraph
import struct PackageGraph.ResolvedModule
import struct PackageGraph.ResolvedPackage

import struct PackageLoading.FileRuleDescription
import struct PackageLoading.TargetSourcesBuilder
import struct PackageLoading.GeneratedFiles

import struct SwiftBuild.Pair
import enum SwiftBuild.ProjectModel
import struct SwiftBuild.SwiftBuildFileType

/// Helper type to create PIF **project** and **targets** for a given package.
struct PackagePIFProjectBuilder {
    let pifBuilder: PackagePIFBuilder
    let package: PackageGraph.ResolvedPackage
    let packageManifest: PackageModel.Manifest
    let modulesGraph: PackageGraph.ModulesGraph

    var project: ProjectModel.Project

    let binaryGroupKeyPath: WritableKeyPath<ProjectModel.Group, ProjectModel.Group>
    var binaryGroup: ProjectModel.Group {
        get { self.project.mainGroup[keyPath: self.binaryGroupKeyPath] }
        set { self.project.mainGroup[keyPath: self.binaryGroupKeyPath] = newValue }
    }

    let additionalFilesGroupKeyPath: WritableKeyPath<ProjectModel.Group, ProjectModel.Group>
    var additionalFilesGroup: ProjectModel.Group {
        get { self.project.mainGroup[keyPath: self.additionalFilesGroupKeyPath] }
        set { self.project.mainGroup[keyPath: self.additionalFilesGroupKeyPath] = newValue }
    }

    let declaredPlatforms: [PackageModel.Platform]?
    let deploymentTargets: [PackageModel.Platform: String?]

    /// Current set of names of any package products that are explicitly declared dynamic libraries.
    private let dynamicLibraryProductNames: Set<String>

    /// Module names that are direct dependencies of dynamic library products.
    /// These modules should be compiled without static linking on Windows.
    var modulesInDynamicLibraries: Set<String> = []

    /// Module names that are direct dependencies of automatic libraries which may be
    /// promoted to dynamic. These modules should be compiled without static linking on Windows
    /// if the corresponding target builds dynamically.
    var modulesInPromotableAutomaticLibraries: [String: Set<GUID>] = [:]

    /// FIXME: We should eventually clean this up but right now we have to carry over this
    /// bit of information from processing the *products* to processing the *targets*.
    var mainModuleTargetNamesWithResources: Set<String> = []

    /// Names of modules for which a resource-bundle target has actually been created (in `addResourceBundle`).
    private var moduleNamesWithResourceBundleTargets: Set<String> = []

    var builtModulesAndProducts: [PackagePIFBuilder.ModuleOrProduct]

    func log(
        _ severity: Diagnostic.Severity,
        indent: UInt = 0,
        _ message: String,
        sourceFile: StaticString = #fileID,
        sourceLine: UInt = #line
    ) {
        self.pifBuilder.observabilityScope.logPIF(
            severity,
            indent: indent,
            message,
            sourceFile: sourceFile,
            sourceLine: sourceLine
        )
    }

    init(createForPackage package: PackageGraph.ResolvedPackage, builder: PackagePIFBuilder) {
        // Create a PIF project using an identifier that's based on the normalized absolute path of the package.
        // We use the package manifest path as the project path, and the package path as the project's base source
        // directory.
        // FIXME: The PIF creation should ideally be done on a background thread.
        var pifProject = ProjectModel.Project(
            id: "PACKAGE:\(package.identity)",
            path: package.manifest.path.pathString,
            projectDir: package.path.pathString,
            name: package.name,
            developmentRegion: package.manifest.defaultLocalization
        )

        let additionalFilesGroupKeyPath = pifProject.mainGroup.addGroup { id in
            ProjectModel.Group(
                id: id,
                path: "/",
                pathBase: .absolute,
                name: "AdditionalFiles"
            )
        }
        let binaryGroupKeyPath = pifProject.mainGroup.addGroup { id in
            ProjectModel.Group(
                id: id,
                path: "/",
                pathBase: .absolute,
                name: "Binaries"
            )
        }

        // Test modules have a higher minimum deployment target by default,
        // so we favor non-test modules as representative for the package's deployment target.
        let firstModule = package.modules.first { $0.type != .test } ?? package.modules.first

        let moduleDeploymentTargets = firstModule?.deploymentTargets(using: builder.delegate)

        // The deployment targets are passed through to the eventual `ModuleOrProduct` values,
        // so that querying them yields reasonable results for those build settings.
        var deploymentTargets: [PackageModel.Platform: String?] = [
            .macOS: moduleDeploymentTargets?[.macOS],
            .macCatalyst: moduleDeploymentTargets?[.macCatalyst],
            .iOS: moduleDeploymentTargets?[.iOS],
            .tvOS: moduleDeploymentTargets?[.tvOS],
            .watchOS: moduleDeploymentTargets?[.watchOS],
            .visionOS: moduleDeploymentTargets?[.visionOS],
            .driverKit: moduleDeploymentTargets?[.driverKit],
        ]
        let declaredPlatforms = firstModule?.declaredPlatforms

        // Compute the names of all explicitly dynamic library products, we need to avoid
        // name clashes with any package targets we could decide to build dynamically.
        let allPackages = builder.modulesGraph.packages
        let dynamicLibraryProductNames = Set(
            allPackages
                .flatMap(\.products)
                .filter { $0.type == .library(.dynamic) }
                .map(\.name)
        )

        self.pifBuilder = builder
        self.package = package
        self.packageManifest = self.pifBuilder.packageManifest
        self.modulesGraph = self.pifBuilder.modulesGraph
        self.project = pifProject
        self.binaryGroupKeyPath = binaryGroupKeyPath
        self.additionalFilesGroupKeyPath = additionalFilesGroupKeyPath
        self.declaredPlatforms = declaredPlatforms
        self.deploymentTargets = deploymentTargets
        self.dynamicLibraryProductNames = dynamicLibraryProductNames
        self.builtModulesAndProducts = []
    }

    // MARK: - Handling Resources

    /// - Parameter platformFilters: The platforms for which the target depends on the bundle.
    ///   An empty set means all platforms.
    mutating func addResourceBundle(
        for module: PackageGraph.ResolvedModule,
        targetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
        generatedResourceFiles: [String],
        platformFilters: Set<ProjectModel.PlatformFilter> = []
    ) throws -> (PackagePIFBuilder.EmbedResourcesResult, PackagePIFBuilder.ModuleOrProduct?) {
        if module.resources.isEmpty && generatedResourceFiles.isEmpty {
            return (PackagePIFBuilder.EmbedResourcesResult(
                bundleName: nil,
                shouldGenerateBundleAccessor: false,
                shouldGenerateEmbedInCodeAccessor: false
            ), nil)
        }

        let bundleName = self.resourceBundleName(forModuleName: module.name)
        let resourceBundleGUID = self.pifTargetIdForResourceBundle(module.name)
        let resourcesTargetKeyPath = try self.project.addTarget { _ in
            ProjectModel.Target(
                id: resourceBundleGUID,
                productType: .bundle,
                name: bundleName,
                productName: bundleName
            )
        }
        self.moduleNamesWithResourceBundleTargets.insert(module.name)
        var resourcesTarget: ProjectModel.Target { self.project[keyPath: resourcesTargetKeyPath] }

        self.project[keyPath: targetKeyPath].common.addDependency(
            on: resourcesTarget.id,
            platformFilters: platformFilters,
            linkProduct: false
        )
        self.log(.debug, indent: 1, "Added dependency on resource target '\(resourcesTarget.id)'")

        for pluginModule in module.pluginsAppliedToModule {
            self.project[keyPath: resourcesTargetKeyPath].common.addDependency(
                on: pluginModule.pifTargetGUID,
                platformFilters: [],
                linkProduct: false
            )
        }

        self.log(
            .debug,
            indent: 1,
            "Created target '\(resourcesTarget.id)' of type '\(resourcesTarget.productType)' " +
            "with name '\(resourcesTarget.name)' and product name '\(resourcesTarget.productName)'"
        )

        var settings: ProjectModel.BuildSettings = self.package.underlying.packageBaseBuildSettings
        settings[.TARGET_NAME] = bundleName
        settings[.TARGET_TEMP_DIR_SUFFIX] = "-b"
        settings[.PRODUCT_NAME] = "$(TARGET_NAME)"
        settings[.PRODUCT_MODULE_NAME] = bundleName
        settings[.PRODUCT_BUNDLE_IDENTIFIER] = "\(self.package.identity).\(module.name).resources"
            .spm_mangledToBundleIdentifier()
        // Resource bundles are not executable. Setting the name to an empty string will
        // omit the CFBundleExecutable key from the Info.plist.
        settings[.EXECUTABLE_NAME] = ""
        settings[.GENERATE_INFOPLIST_FILE] = "YES"
        settings[.PACKAGE_RESOURCE_TARGET_KIND] = "resource"
        // Don't strip binaries that happen to be resources.
        settings[.COPY_PHASE_STRIP] = "NO"

        settings[.COREML_COMPILER_CONTAINER] = "swift-package"
        settings[.COREML_CODEGEN_LANGUAGE] = "None"

        self.project[keyPath: resourcesTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(id: id, name: "Debug", settings: settings)
        }
        self.project[keyPath: resourcesTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(id: id, name: "Release", settings: settings)
        }

        let result = self.processResources(
            for: module,
            sourceModuleTargetKeyPath: targetKeyPath,
            resourceBundleTargetKeyPath: resourcesTargetKeyPath,
            generatedResourceFiles: generatedResourceFiles
        )

        let resourceBundle = PackagePIFBuilder.ModuleOrProduct(
            type: .resourceBundle,
            name: bundleName,
            moduleName: bundleName,
            pifTarget: .target(resourcesTarget),
            indexableFileURLs: [],
            headerFiles: [],
            linkedPackageBinaries: [],
            swiftLanguageVersion: nil,
            declaredPlatforms: [],
            deploymentTargets: [:],
            toolsVersion: pifBuilder.packageManifest.toolsVersion
        )

        return (result, resourceBundle)
    }

    mutating func processResources(
        for module: PackageGraph.ResolvedModule,
        sourceModuleTargetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
        resourceBundleTargetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>?,
        generatedResourceFiles: [String]
    ) -> PackagePIFBuilder.EmbedResourcesResult {
        if module.resources.isEmpty && generatedResourceFiles.isEmpty {
            return PackagePIFBuilder.EmbedResourcesResult(
                bundleName: nil,
                shouldGenerateBundleAccessor: false,
                shouldGenerateEmbedInCodeAccessor: false
            )
        }
        // If resourceBundleTarget is nil, we add resources to the sourceModuleTarget instead.
        let targetForResourcesKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target> =
            resourceBundleTargetKeyPath ?? sourceModuleTargetKeyPath

        // Generated resources get a default treatment for rule and localization.
        let generatedResources = generatedResourceFiles.compactMap {
            PackagePIFBuilder.Resource(path: $0, rule: .process(localization: nil))
        }

        let resources = module.resources.map { PackagePIFBuilder.Resource($0) } + generatedResources
        let shouldGenerateBundleAccessor = resources.anySatisfy { $0.rule != .embedInCode }
        let shouldGenerateEmbedInCodeAccessor = resources.anySatisfy { $0.rule == .embedInCode }

        // A resource that a plugin build command makes has the platform filters of that command.
        let generatedFilePlatformFilters = platformFiltersOfPluginGeneratedFiles(for: module)

        for resource in resources {
            let resourcePath = resource.path
            let platformFilters = (try? AbsolutePath(validating: resourcePath)).flatMap { generatedFilePlatformFilters[$0] } ?? []
            // Add a file reference for the resource. We use an absolute path, as for all the other files,
            // but we should be able to optimize this later by making it group-relative.
            let ref = self.project.mainGroup.addFileReference { id in
                ProjectModel.FileReference(id: id, path: resourcePath, pathBase: .absolute)
            }

            // CoreData files should also be in the actual target because they
            // can end up generating code during the build.
            // The build system will only perform codegen tasks for the main target in this case.
            let isCoreDataFile = [SwiftBuild.SwiftBuildFileType.xcdatamodeld, .xcdatamodel]
                .contains { $0.fileTypes.contains(resourcePath.pathExtension) }

            if isCoreDataFile {
                self.project[keyPath: sourceModuleTargetKeyPath].addSourceFile { id in
                    BuildFile(id: id, fileRef: ref, platformFilters: platformFilters)
                }
                self.log(.debug, indent: 2, "Added core data resource as source file '\(resourcePath)'")
            }

            // Core ML files need to be included in the source module as well, because there is code generation.
            let coreMLFileTypes: [SwiftBuild.SwiftBuildFileType] = [.mlmodel, .mlpackage]
            let isCoreMLFile = coreMLFileTypes.contains { $0.fileTypes.contains(resourcePath.pathExtension) }

            if isCoreMLFile {
                self.project[keyPath: sourceModuleTargetKeyPath].addSourceFile { id in
                    BuildFile(id: id, fileRef: ref, generatedCodeVisibility: .public, platformFilters: platformFilters)
                }
                self.log(.debug, indent: 2, "Added coreml resource as source file '\(resourcePath)'")
            }

            // Metal source code needs to be added to the source build phase.
            let isMetalFile = SwiftBuild.SwiftBuildFileType.metal.fileTypes.contains(resourcePath.pathExtension)

            if isMetalFile, case .process = resource.rule {
                self.project[keyPath: targetForResourcesKeyPath].addSourceFile { id in
                    BuildFile(id: id, fileRef: ref, platformFilters: platformFilters)
                }
            } else {
                let swiftBuildResourceRule: BuildFile.ResourceRule
                switch resource.rule {
                case .process:
                    swiftBuildResourceRule = .process
                case .copy:
                    swiftBuildResourceRule = .copy
                case .embedInCode:
                    swiftBuildResourceRule = .embedInCode
                }
                self.project[keyPath: targetForResourcesKeyPath].addResourceFile { id in
                    BuildFile(
                        id: id,
                        fileRef: ref,
                        platformFilters: platformFilters,
                        resourceRule: swiftBuildResourceRule
                    )
                }
            }

            // Asset Catalogs need to be included in the sources modules for generated asset symbols.
            let isAssetCatalog = resourcePath.pathExtension == "xcassets"
            if isAssetCatalog {
                self.project[keyPath: sourceModuleTargetKeyPath].addSourceFile { id in
                    BuildFile(id: id, fileRef: ref, platformFilters: platformFilters)
                }
                self.log(.debug, indent: 2, "Added asset catalog as source file '\(resourcePath)'")
            }

            // String Catalogs can also generate symbols.
            if SwiftBuild.SwiftBuildFileType.xcstrings.fileTypes.contains(resourcePath.pathExtension) {
                self.project[keyPath: sourceModuleTargetKeyPath].addSourceFile { id in
                    BuildFile(id: id, fileRef: ref, platformFilters: platformFilters)
                }
                self.log(.debug, indent: 2, "Added string catalog as source file '\(resourcePath)'")
            }

            self.log(.debug, indent: 2, "Added resource file '\(resourcePath)'")
        }

        let resourceBundleTargetName: String?
        if let resourceBundleTargetKeyPath {
            let resourceBundleTarget = self.project[keyPath: resourceBundleTargetKeyPath]
            resourceBundleTargetName = resourceBundleTarget.name
        } else {
            resourceBundleTargetName = nil
        }

        return PackagePIFBuilder.EmbedResourcesResult(
            bundleName: resourceBundleTargetName,
            shouldGenerateBundleAccessor: shouldGenerateBundleAccessor,
            shouldGenerateEmbedInCodeAccessor: shouldGenerateEmbedInCodeAccessor
        )
    }

    func resourceBundleTargetKeyPath(
        forModuleName name: String
    ) -> WritableKeyPath<ProjectModel.Project, ProjectModel.Target>? {
        // Skip the `findTarget` scan for modules that have no resource-bundle target, which is
        // the common case. Performing the scan for every module would make PIF construction O(n^2)
        // on the number of targets. When a bundle does exist, fall through to the scan.
        guard self.moduleNamesWithResourceBundleTargets.contains(name) else { return nil }
        let resourceBundleGUID = self.pifTargetIdForResourceBundle(name)
        let targetKeyPath = self.project.findTarget(id: resourceBundleGUID)
        return targetKeyPath
    }

    func pifTargetIdForResourceBundle(_ name: String) -> GUID {
        GUID("PACKAGE-RESOURCE:\(name)")
    }

    func resourceBundleName(forModuleName name: String) -> String {
        "\(self.package.name)_\(name)"
    }

    // MARK: - Plugin Helpers

    /// Helper function that compiles the plugin-generated files for a target,
    /// optionally also adding the corresponding plugin-provided commands to the PIF target.
    ///
    /// The reason we might not add them is that some targets are derivatives of other targets — in such cases,
    /// only the primary target adds the build tool commands to the PIF target.
    mutating func computePluginGeneratedFiles(
        module: PackageGraph.ResolvedModule,
        targetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
        addBuildToolPluginCommands: Bool
    ) -> GeneratedFiles {
        var generatedFiles = GeneratedFiles()
        guard let pluginResults = pifBuilder.buildToolPluginResultsByTargetName[module.name] else {
            // We found no results for the target.
            return generatedFiles
        }

        for pluginResult in pluginResults {
            // Process the results of applying any build tool plugins on the target.
            // If we've been asked to add build tool commands for the result, we do so now.
            if addBuildToolPluginCommands {
                for command in pluginResult.buildCommands {
                    self.addBuildToolCommand(command, to: targetKeyPath)
                }
            }

            // Process all the paths of derived output paths using the same rules as for source.
            for command in pluginResult.buildCommands {
                let files = self.process(
                    pluginGeneratedFilePaths: command.absoluteOutputPaths,
                    forModule: module,
                    toolsVersion: self.package.manifest.toolsVersion
                )

                generatedFiles.add(files)
                if !files.headers.isEmpty {
                    // Capture the public include directory if there were header files generated there
                    // Hardcoding as the default for now
                    let publicDir = command.pluginOutputDir.appending(ClangModule.defaultPublicHeadersComponent)
                    if files.headers.contains(where: { $0.isDescendantOfOrEqual(to: publicDir) }) {
                        generatedFiles.publicHeaderPaths.append(publicDir)
                    }
                }
            }

            let files = self.process(
                pluginGeneratedFilePaths: pluginResult.prebuildCommandOutputPaths,
                forModule: module,
                toolsVersion: self.package.manifest.toolsVersion)
            generatedFiles.add(files)
        }

        return generatedFiles
    }

    /// Helper function for adding build tool commands to the right PIF target depending on whether they generate
    /// sources or resources.
    mutating func addBuildToolCommands(
        module: PackageGraph.ResolvedModule,
        sourceModuleTargetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
        resourceBundleTargetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
        sourceFilePaths: [AbsolutePath],
        resourceFilePaths: [String]
    ) {
        guard let pluginResults = pifBuilder.buildToolPluginResultsByTargetName[module.name] else {
            return
        }

        for pluginResult in pluginResults {
            for command in pluginResult.buildCommands {
                let producesResources = Set(command.outputPaths).intersection(resourceFilePaths).hasContent

                if producesResources {
                    self.addBuildToolCommand(command, to: resourceBundleTargetKeyPath)
                } else {
                    self.addBuildToolCommand(command, to: sourceModuleTargetKeyPath)
                }
            }
        }
    }

    /// Adds build rules to `pifTarget` for any build tool   commands from invocation results.
    /// Returns the absolute paths of any generated source files that should be added to the sources build phase of the
    /// PIF target.
    mutating func addBuildToolCommands(
        from pluginInvocationResults: [PackagePIFBuilder.BuildToolPluginInvocationResult],
        targetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
        addBuildToolPluginCommands: Bool
    ) -> [String] {
        var generatedSourceFileAbsPaths: [String] = []
        for result in pluginInvocationResults {
            // Create build rules for all the commands in the result.
            if addBuildToolPluginCommands {
                for command in result.buildCommands {
                    self.addBuildToolCommand(command, to: targetKeyPath)
                }
            }
            // Add the paths of the generated source files, so that they can be added to the Sources build phase.
            generatedSourceFileAbsPaths.append(contentsOf: result.allDerivedOutputPaths.map(\.pathString))
        }
        return generatedSourceFileAbsPaths
    }

    /// Adds a single plugin-created build command to a PIF target.
    mutating func addBuildToolCommand(
        _ command: PackagePIFBuilder.CustomBuildCommand,
        to targetKeyPath: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>
    ) {
        var commandLine = [command.executable] + command.arguments
        if let sandbox = command.sandboxProfile, !pifBuilder.delegate.isPluginExecutionSandboxingDisabled {
            commandLine = try! sandbox.apply(to: commandLine, fileSystem: self.pifBuilder.fileSystem)
        }

        self.project[keyPath: targetKeyPath].customTasks.append(
            ProjectModel.CustomTask(
                commandLine: commandLine,
                environment: command.environment.map { Pair($0, $1) }.sorted(by: <),
                workingDirectory: command.workingDir?.pathString,
                executionDescription: command.displayName ?? "Performing build tool plugin command",
                inputFilePaths: [command.executable] + command.inputPaths.map(\.pathString),
                outputFilePaths: command.outputPaths,
                enableSandboxing: false,
                preparesForIndexing: true,
                alwaysOutOfDate: false,
                platformFilters: command.platformFilters
            )
        )
    }

    /// Returns the platform filters of the resource bundle of `module`, or an empty set for all platforms.
    ///
    /// The resource bundle applies to only some platforms if all of its resources come from plugin commands
    /// with platform filters. On other platforms, the target has no resources, the same as in the native build.
    func resourceBundlePlatformFilters(
        for module: PackageGraph.ResolvedModule,
        generatedResourceFiles: [String]
    ) -> Set<ProjectModel.PlatformFilter> {
        guard module.resources.isEmpty, !generatedResourceFiles.isEmpty else { return [] }
        let filtersByPath = platformFiltersOfPluginGeneratedFiles(for: module)
        var bundleFilters = Set<ProjectModel.PlatformFilter>()
        for file in generatedResourceFiles {
            // A resource without filters, or from outside a plugin command, applies to all platforms.
            guard let path = try? AbsolutePath(validating: file), let filters = filtersByPath[path], !filters.isEmpty else {
                return []
            }
            bundleFilters.formUnion(filters)
        }
        return bundleFilters
    }

    /// Returns the platform filters of each file that a build command from a plugin makes for `module`.
    ///
    /// The build system adds a generated file to a configured target only if its filters match.
    /// A file has no filter if one of the commands that make it has no filter.
    func platformFiltersOfPluginGeneratedFiles(
        for module: PackageGraph.ResolvedModule
    ) -> [AbsolutePath: Set<ProjectModel.PlatformFilter>] {
        var filtersByPath: [AbsolutePath: Set<ProjectModel.PlatformFilter>] = [:]
        for pluginResult in pifBuilder.buildToolPluginResultsByTargetName[module.name] ?? [] {
            for command in pluginResult.buildCommands {
                for path in command.absoluteOutputPaths {
                    if let existingFilters = filtersByPath[path] {
                        // Combine the filters. An empty set matches all platforms, so it stays empty.
                        filtersByPath[path] = existingFilters.isEmpty || command.platformFilters.isEmpty
                            ? []
                            : existingFilters.union(command.platformFilters)
                    } else {
                        filtersByPath[path] = command.platformFilters
                    }
                }
            }
        }
        return filtersByPath
    }

    /// Processes the paths of plugin-generated files for a particular package target,
    /// returning paths of those that should be treated as sources vs resources.
    private func process(
        pluginGeneratedFilePaths: [AbsolutePath],
        forModule module: PackageGraph.ResolvedModule,
        toolsVersion: PackageModel.ToolsVersion?
    ) -> GeneratedFiles {
        precondition(module.isSourceModule)

        // If we have no tools version, all files are treated as *source* files.
        guard let toolsVersion else {
            return GeneratedFiles()
        }

        // Use the `TargetSourcesBuilder` from libSwiftPM to split the generated files into sources and resources.
        return TargetSourcesBuilder.computeContents(
            for: pluginGeneratedFilePaths,
            toolsVersion: toolsVersion,
            additionalFileRules: Self.additionalFileRules,
            defaultLocalization: module.defaultLocalization,
            module: module.underlying,
            observabilityScope: pifBuilder.observabilityScope
        )
    }

    private static let additionalFileRules: [FileRuleDescription] =
        FileRuleDescription.xcbuildFileTypes + [
            FileRuleDescription(
                rule: .compile,
                toolsVersion: .v5_5,
                fileTypes: ["docc"]
            ),
            FileRuleDescription(
                rule: .processResource(localization: .none),
                toolsVersion: .v5_7,
                fileTypes: ["mlmodel", "mlpackage"]
            ),
            FileRuleDescription(
                rule: .processResource(localization: .none),
                toolsVersion: .v5_7,
                fileTypes: ["rkassets"] // visionOS
            ),
        ]

    // MARK: - General Helpers

    func installPath(for product: PackageModel.Product) -> String {
        if let customInstallPath = pifBuilder.delegate.customInstallPath(product: product) {
            customInstallPath
        } else {
            "/usr/local/lib"
        }
    }

    /// Always create a dynamic variant for targets, for automatic resolution of diamond problems,
    /// unless there is a potential name clash with an explicitly *dynamic library* product.
    ///
    /// Swift Build will emit a diagnostic if such a package target is part of a diamond.
    func shouldOfferDynamicTarget(_ targetName: String) -> Bool {
        !self.dynamicLibraryProductNames.contains(targetName)
    }
}
