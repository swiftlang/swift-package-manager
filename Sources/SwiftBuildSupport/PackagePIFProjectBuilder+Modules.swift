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
import struct TSCBasic.OrderedSet
import TSCUtility

import struct Basics.AbsolutePath
import struct Basics.RelativePath
import class Basics.ObservabilitySystem
import func Basics.resolveSymlinks
import struct Basics.SourceControlURL

import class PackageModel.Manifest
import class PackageModel.Module
import class PackageModel.BinaryModule
import struct PackageModel.Platform
import class PackageModel.PrebuiltTarget
import enum PackageModel.PrebuiltsPlatform
import class PackageModel.Product
import class PackageModel.SystemLibraryModule

import struct PackageGraph.ResolvedModule
import struct PackageGraph.ResolvedPackage

import struct PackageLoading.GeneratedFiles

import enum SwiftBuild.ProjectModel

/// Extension to create PIF **modules** for a given package.
extension PackagePIFProjectBuilder {
    // MARK: - Plugin Modules

    mutating func makePluginModule(_ pluginModule: PackageGraph.ResolvedModule) throws {
        precondition(pluginModule.type == .plugin)

        // Create an executable PIF target in order to get specialization.
        let pluginTargetKeyPath = try self.project.addTarget { _ in
            ProjectModel.Target(
                id: pluginModule.pifTargetGUID,
                productType: .hostBuildTool,
                name: pluginModule.name,
                productName: pluginModule.name
            )
        }
        do {
            let pluginTarget = self.project[keyPath: pluginTargetKeyPath]
            log(
                .debug,
                "Created target '\(pluginTarget.id)' of type " +
                "\(pluginTarget.productType) and name '\(pluginTarget.name)'"
            )
        }

        var buildSettings: ProjectModel.BuildSettings = self.package.underlying.packageBaseBuildSettings

        // Add the dependencies.
        var pluginTarget = self.project[keyPath: pluginTargetKeyPath]
        let mainModuleProducts = self.package.products.filter(\.isMainModuleProduct)
        pluginModule.recursivelyTraverseTransitiveLinkageDependencies(
            includeDependenciesOfMacros: [],
            toolsVersion: self.package.manifest.toolsVersion
        ) { dependency, dependencyPlatformFilters in
            switch dependency {
            case .module(let moduleDependency, _):
                // This assertion is temporarily disabled since we may see targets from
                // _other_ packages, but this should be resolved; see rdar://95467710.
                /* assert(moduleDependency.packageName == self.package.name) */

                switch moduleDependency.type {
                case .executable, .snippet:
                    // For executable targets, add a build time dependency on the product.
                    // FIXME: Maybe we should we do this at the libSwiftPM level.
                    let productDependency = moduleDependency
                        .productRepresentingDependencyOfBuildPlugin(in: mainModuleProducts)

                    if let productDependency {
                        pluginTarget.common.addDependency(
                            on: productDependency.pifTargetGUID,
                            platformFilters: dependencyPlatformFilters
                        )
                        log(.debug, indent: 1, "Added dependency on product '\(productDependency.pifTargetGUID)'")
                    } else {
                        log(
                            .debug,
                            indent: 1,
                            "Could not find a build plugin product to depend on for target '\(moduleDependency.pifTargetGUID)'"
                        )
                    }

                case .library, .systemModule, .test, .binary, .plugin, .macro, .prebuilt, .custom:
                    let dependencyGUID = moduleDependency.pifTargetGUID
                    pluginTarget.common.addDependency(
                        on: dependencyGUID,
                        platformFilters: dependencyPlatformFilters
                    )
                    log(.debug, indent: 1, "Added dependency on target '\(dependencyGUID)'")

                }

            case .product(let productDependency, _):
                // Do not add a dependency for binary-only executable products since they are not part of the build.
                if productDependency.isBinaryOnlyExecutableProduct {
                    break
                }

                if !pifBuilder.delegate.shouldSuppressProductDependency(
                    product: productDependency.underlying,
                    buildSettings: &buildSettings
                ) {
                    let dependencyGUID = productDependency.pifTargetGUID

                    pluginTarget.common.addDependency(
                        on: dependencyGUID,
                        platformFilters: dependencyPlatformFilters
                    )
                    log(.debug, indent: 1, "Added dependency on product '\(dependencyGUID)'")
                }
            }
        }

        // Any dependencies of plugin targets need to be built for the host.
        buildSettings[.SUPPORTED_PLATFORMS] = ["$(HOST_PLATFORM)"]

        pluginTarget.common.addBuildConfig { id in
            BuildConfig(id: id, name: "Debug", settings: buildSettings)
        }
        pluginTarget.common.addBuildConfig { id in
            BuildConfig(id: id, name: "Release", settings: buildSettings)
        }
        self.project[keyPath: pluginTargetKeyPath] = pluginTarget

        let pluginModuleMetadata = PackagePIFBuilder.ModuleOrProduct(
            type: .plugin,
            name: pluginModule.name,
            moduleName: pluginModule.name,
            pifTarget: .target(self.project[keyPath: pluginTargetKeyPath]),
            indexableFileURLs: [],
            headerFiles: [],
            pluginScriptSourcePaths: pluginModule.sources.paths,
            linkedPackageBinaries: [],
            swiftLanguageVersion: nil,
            declaredPlatforms: self.declaredPlatforms,
            deploymentTargets: self.deploymentTargets,
            toolsVersion: pifBuilder.packageManifest.toolsVersion
        )
        self.builtModulesAndProducts.append(pluginModuleMetadata)
    }

    // MARK: - Macro Modules

    mutating func makeMacroModule(_ macroModule: PackageGraph.ResolvedModule) throws {
        precondition(macroModule.type == .macro)

        let (builtMacroModule, _) = try buildSourceModule(macroModule, type: .macro)
        self.builtModulesAndProducts.append(builtMacroModule)

        // We also create a testable version of the macro, similar to what we're doing for regular executable targets.
        let (builtTestableMacroModule, _) = try buildSourceModule(
            macroModule,
            type: .executable,
            targetSuffix: .testable
        )
        self.builtModulesAndProducts.append(builtTestableMacroModule)
    }

    // MARK: - Library Modules

    // Build a *static library* that can be linked together into other products.
    mutating func makeLibraryModule(_ libraryModule: PackageGraph.ResolvedModule) throws {
        precondition(libraryModule.type == .library)

        let (staticLibrary, resourceBundleName) = try buildSourceModule(libraryModule, type: .staticLibrary)
        self.builtModulesAndProducts.append(staticLibrary)

        if self.shouldOfferDynamicTarget(libraryModule.name) {
            var (dynamicLibraryVariant, _) = try buildSourceModule(
                libraryModule,
                type: .dynamicLibrary,
                targetSuffix: .dynamic,
                addBuildToolPluginCommands: false,
                inputResourceBundleName: resourceBundleName
            )
            dynamicLibraryVariant.isDynamicLibraryVariant = true
            self.builtModulesAndProducts.append(dynamicLibraryVariant)

            guard let pifTarget = staticLibrary.pifTarget,
                  let pifTargetKeyPath = self.project.findTarget(id: pifTarget.id),
                  let dynamicPifTarget = dynamicLibraryVariant.pifTarget
            else {
                fatalError("Could not assign dynamic PIF target")
            }
            self.project[keyPath: pifTargetKeyPath].dynamicTargetVariantId = dynamicPifTarget.id
        }
    }

    // MARK: - Test Support Modules

    // Build a test module that is depended upon by other test modules as a static library.
    mutating func makeTestSupportModule(_ testModule: PackageGraph.ResolvedModule) throws {
        precondition(testModule.type == .test)
        let (staticLibrary, _) = try buildSourceModule(testModule, type: .staticLibrary)
        self.builtModulesAndProducts.append(staticLibrary)
    }

    // MARK: - Executable Source Modules

    /// If we're building an *executable* and the tools version is new enough,
    /// we also construct a testable version of said executable.
    mutating func makeTestableExecutableSourceModule(_ executableModule: PackageGraph.ResolvedModule) throws {
        precondition(executableModule.type == .executable)
        guard self.package.manifest.toolsVersion >= .v5_5 else { return }

        let inputResourceBundleName: String? = if mainModuleTargetNamesWithResources.contains(executableModule.name) {
            resourceBundleName(forModuleName: executableModule.name)
        } else {
            nil
        }

        let (testableExecutableModule, _) = try buildSourceModule(
            executableModule,
            type: .executable,
            targetSuffix: .testable,
            addBuildToolPluginCommands: false,
            inputResourceBundleName: inputResourceBundleName
        )
        self.builtModulesAndProducts.append(testableExecutableModule)
    }

    // MARK: - Source Modules

    enum SourceModuleType: String {
        case dynamicLibrary
        case staticLibrary
        case executable
        case macro
    }

    static func createBinaryModuleFileReference(_ binaryModule: BinaryModule, id: ProjectModel.GUID) -> FileReference {
        let fileTypeIdentifier: String?
        switch binaryModule.kind {
        case .artifactsArchive:
            fileTypeIdentifier = "wrapper.artifactbundle"
        case .xcframework:
            fileTypeIdentifier = "wrapper.xcframework"
        case .unknown:
            fileTypeIdentifier = nil
        }
        return FileReference(id: id, path: binaryModule.artifactPath.pathString, fileType: fileTypeIdentifier)
    }

    /// Configures module map settings for a Swift-only or mixed-source source target.
    func configureSwiftTargetModuleMap(
        for sourceModule: PackageGraph.ResolvedModule,
        targetSuffix: TargetSuffix?,
        generatedFiles: GeneratedFiles?,
        settings: inout BuildSettings,
        impartedSettings: inout BuildSettings
    ) throws -> (contents: String?, path: String?) {
        // The generated header should be adjacent to the generated module map.
        settings[.SWIFT_OBJC_INTERFACE_HEADER_DIR] = "$(GENERATED_MODULEMAP_DIR)"
        settings[.SWIFT_OBJC_INTERFACE_HEADER_NAME] = "\(sourceModule.name)-Swift.h"

        // Ensure the generated module map of the testable variant of an executable/macro does not conflict with the
        // primary copy.
        let moduleMapSuffix: TargetSuffix? = targetSuffix == .testable ? targetSuffix : nil
        let moduleMapFileName = "\(sourceModule.name)\(moduleMapSuffix.uniqueDescription(forName: sourceModule.name)).modulemap"
        let generatedModuleMapPath = try RelativePath(
            validating: "$(GENERATED_MODULEMAP_DIR)/\(moduleMapFileName)"
        ).pathString

        var cUmbrellaDeclaration: String? = nil
        if let generatedFiles, let pluginGeneratedModuleMapPath = generatedFiles.moduleMaps.first?.pathString {
            if case let .custom(customModuleMapPath) = sourceModule.moduleMapType {
                pifBuilder.observabilityScope.emit(
                    severity: .error,
                    message: "Multiple module maps found for target \(sourceModule.name): \(customModuleMapPath), \(generatedFiles.moduleMaps.map(\.pathString).joined(separator: ", "))"
                )
                return (nil, nil)
            }
            if generatedFiles.moduleMaps.count > 1 {
                pifBuilder.observabilityScope.emit(
                    severity: .error,
                    message: "Multiple module maps found for target \(sourceModule.name): \(generatedFiles.moduleMaps.map(\.pathString).joined(separator: ", "))"
                )
                return (nil, nil)
            }
            settings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                $0.append(contentsOf: [
                    "-import-underlying-module",
                    "-Xcc", "-fmodule-map-file=\(pluginGeneratedModuleMapPath)",
                ])
            }
            self.impartModuleMap(at: pluginGeneratedModuleMapPath, to: &impartedSettings)
            return (nil, pluginGeneratedModuleMapPath)
        } else {
            switch sourceModule.moduleMapType {
            case .umbrellaHeader(let path):
                log(.debug, "\(package.name).\(sourceModule.name) generated umbrella header")
                cUmbrellaDeclaration = "umbrella header \"\(path.escapedPathString)\""
            case .umbrellaDirectory(let path):
                log(.debug, "\(package.name).\(sourceModule.name) generated umbrella directory")
                cUmbrellaDeclaration = "umbrella \"\(path.escapedPathString)\""
            case .custom(let customModuleMapPath):
                let customModuleMapPathString = customModuleMapPath.pathString
                settings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                    $0.append(contentsOf: [
                        "-import-underlying-module",
                        "-Xcc", "-fmodule-map-file=\(customModuleMapPathString)",
                    ])
                }
                self.impartModuleMap(at: customModuleMapPathString, to: &impartedSettings)
                return (nil, customModuleMapPathString)
            case nil, .some(.none):
                break
            }
        }

        let moduleMapFileContents: String
        if let cUmbrellaDeclaration {
            // If the target has a public C interface, set the top-level module map contents and allow
            // Swift Build to inject the submodule for the generated header.
            settings[.SWIFT_INSTALL_OBJC_HEADER] = "YES"
            // Opt into Swift Build extending these provided module map contents (the underlying C
            // module) with the generated `.Swift` submodule, forming a single mixed-language module.
            settings[.SWIFT_EXTEND_MODULEMAP_FILE_CONTENTS] = "YES"
            moduleMapFileContents = """
            module \(sourceModule.c99name) {
            \(cUmbrellaDeclaration)
            export *
            }
            """
            // The target must be able to load its own underlying Clang module when compiling Swift sources.
            settings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                $0.append(contentsOf: ["-Xcc", "-fmodule-map-file=\(generatedModuleMapPath)"])
            }
        } else {
            // In a target with no public C interface, only the generated header is exposed via the Clang module.
            moduleMapFileContents = """
            module \(sourceModule.c99name) {
            header "\(sourceModule.name)-Swift.h"
            export *
            }
            """
        }

        if let includeDirAbsolutePath = sourceModule.includeDirAbsolutePath {
            settings[.GENERATED_HEADER_UNDERLYING_MODULE_INCLUDE_BASE] =
                includeDirAbsolutePath.pathString
        }

        self.impartModuleMap(at: generatedModuleMapPath, to: &impartedSettings)

        return (moduleMapFileContents, generatedModuleMapPath)
    }

    private func impartModuleMap(at moduleMapPath: String, to impartedSettings: inout BuildSettings) {
        // Impart the module map to Clang clients.
        impartedSettings[.OTHER_CFLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
            $0.append("-fmodule-map-file=\(moduleMapPath)")
        }

        // Whether to impart the module map to Swift dependents in addition to Clang dependents.
        // Previously, SwiftPM would only impart the module map for the Swift-generated header on the clang
        // compiles of transitive dependencies. This prevented use of generated C/ObjC interfaces in the API
        // of a Clang target imported by Swift. For example, if:
        // - TargetA is Swift-only and produces a generated header exposing type Foo
        // - TargetB is Clang-only and exposes a function bar which returns a value of type Foo
        // - TargetC is Swift-only and calls bar
        // then TargetA must impart settings on TargetC allowing it to load the underlying Clang module of TargetA. When
        // using a new enough tools version, we impart settings such that this now works.
        let impartsModuleMapToSwiftClients = self.package.manifest.toolsVersion >= .v6_5
        if impartsModuleMapToSwiftClients {
            impartedSettings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                $0.append(contentsOf: ["-Xcc", "-fmodule-map-file=\(moduleMapPath)"])
            }
        }
    }

    /// Constructs a *PIF target* for building a *module* as a particular type.
    /// An optional target identifier suffix is passed when building variants of a target.
    @discardableResult
    private mutating func buildSourceModule(
        _ sourceModule: PackageGraph.ResolvedModule,
        type desiredModuleType: SourceModuleType,
        targetSuffix: TargetSuffix? = nil,
        addBuildToolPluginCommands: Bool = true,
        inputResourceBundleName: String? = nil
    ) throws -> (PackagePIFBuilder.ModuleOrProduct, resourceBundleName: String?) {
        precondition(sourceModule.isSourceModule)

        let productType: ProjectModel.Target.ProductType
        var productName = "$(EXECUTABLE_NAME)"

        switch desiredModuleType {
        case .dynamicLibrary:
            // We are re-using this default for dynamic targets as well.
            if pifBuilder.createDylibForDynamicProducts {
                productType = .dynamicLibrary
            } else {
                productName = "$(WRAPPER_NAME)"
                productType = .framework
            }

        case .staticLibrary:
            productType = .commonStaticArchive

        case .executable:
            productType = .commonObject

        case .macro:
            productType = .hostBuildTool
        }

        // Create a PIF target configured to build a single .o file.
        // For now wrapped in a static archive, since Swift Build can *not* yet produce a single .o as an output.

        // Macros are currently the only target type that requires explicit approval by users.
        let approvedByUser: Bool = if desiredModuleType == .macro {
            // Look up the current approval status in the underlying fingerprint storage.
            pifBuilder.delegate.validateMacroFingerprint(for: sourceModule) == true
        } else {
            true
        }

        let sourceModuleTargetKeyPath = try self.project.addTarget { _ in
            ProjectModel.Target(
                id: sourceModule.pifTargetGUID(suffix: targetSuffix),
                productType: productType,
                name: sourceModule.name,
                productName: productName,
                approvedByUser: approvedByUser
            )
        }
        do {
            let sourceModule = self.project[keyPath: sourceModuleTargetKeyPath]
            log(
                .debug,
                "Created target '\(sourceModule.id)' of type '\(sourceModule.productType)' " +
                "with name '\(sourceModule.name)' and product name '\(sourceModule.productName)'"
            )
        }

        // Deal with any generated source files or resource files.
        let generatedFiles = computePluginGeneratedFiles(
            module: sourceModule,
            targetKeyPath: sourceModuleTargetKeyPath,
            addBuildToolPluginCommands: false
        )

        // Either create or reuse the resource bundle.
        var resourceBundleName = inputResourceBundleName
        let shouldGenerateBundleAccessor: Bool
        let shouldGenerateEmbedInCodeAccessor: Bool
        if resourceBundleName == nil && desiredModuleType != .executable && desiredModuleType != .macro {
            // FIXME: We are not handling resource rules here, but the same is true for non-generated resources.
            // (Today, everything gets essentially treated as `.processResource` even if it may have been declared as
            // `.copy` in the manifest.)
            let (result, resourceBundle) = try addResourceBundle(
                for: sourceModule,
                targetKeyPath: sourceModuleTargetKeyPath,
                generatedResourceFiles: generatedFiles.sortedResourcePaths.map(\.pathString)
            )
            if let resourceBundle { self.builtModulesAndProducts.append(resourceBundle) }

            resourceBundleName = result.bundleName
            shouldGenerateBundleAccessor = result.shouldGenerateBundleAccessor
            shouldGenerateEmbedInCodeAccessor = result.shouldGenerateEmbedInCodeAccessor
        } else {
            // Here we have to assume we need both types of accessors which will always bring in Foundation into the
            // current target
            // through the bundle accessor and will lead to Swift Build evaluating all resources, but neither should
            // technically be a problem.
            // Would still be nice to eventually make this accurate which would require storing these in addition to
            // `inputResourceBundleName`.
            shouldGenerateBundleAccessor = true
            shouldGenerateEmbedInCodeAccessor = true
            if resourceBundleName != nil {
                let resourceTargetID = pifTargetIdForResourceBundle(sourceModule.name)
                self.project[keyPath: sourceModuleTargetKeyPath].common.addDependency(
                    on: resourceTargetID,
                    platformFilters: [],
                    linkProduct: false
                )
            }
        }

        // Find the PIF target for the resource bundle, if any. Otherwise fall back to the module.
        let resourceBundleTargetKeyPath = self.resourceBundleTargetKeyPath(
            forModuleName: sourceModule.name
        ) ?? sourceModuleTargetKeyPath

        // Add build tool commands to the resource bundle target.
        if desiredModuleType != .executable && desiredModuleType != .macro && addBuildToolPluginCommands {
            addBuildToolCommands(
                module: sourceModule,
                sourceModuleTargetKeyPath: sourceModuleTargetKeyPath,
                resourceBundleTargetKeyPath: resourceBundleTargetKeyPath,
                sourceFilePaths: generatedFiles.sources.map(\.self),
                resourceFilePaths: generatedFiles.sortedResourcePaths
            )
        }

        // Create a set of build settings that will be imparted to any target that depends on this one.
        var impartedSettings = BuildSettings()

        // Configure the target-wide build settings. The details depend on the kind of product we're building.
        var settings: BuildSettings = self.package.underlying.packageBaseBuildSettings

        // Ensure the intermediates for this target don't clash with the intermediates of a target representing a package product with the same name
        settings[.TARGET_TEMP_DIR_SUFFIX] = "-t"

        if shouldGenerateBundleAccessor {
            settings[.GENERATE_RESOURCE_ACCESSORS] = "YES"
        }
        if shouldGenerateEmbedInCodeAccessor {
            settings[.GENERATE_EMBED_IN_CODE_ACCESSORS] = "YES"
        }

        // Generate a module map file, if needed.
        let moduleMapFileContents: String?
        let moduleMapPath: String?

        if sourceModule.usesSwift {
            (moduleMapFileContents, moduleMapPath) = try self.configureSwiftTargetModuleMap(
                for: sourceModule,
                targetSuffix: targetSuffix,
                generatedFiles: generatedFiles,
                settings: &settings,
                impartedSettings: &impartedSettings
            )
        } else {
            // Otherwise, this is a C library module and we generate a modulemap if one is already not provided.
            if let pluginGeneratedModuleMapPath = generatedFiles.moduleMaps.first?.pathString {
                if case let .custom(customModuleMapPath) = sourceModule.moduleMapType {
                    moduleMapFileContents = nil
                    moduleMapPath = nil
                    pifBuilder.observabilityScope.emit(
                        severity: .error,
                        message: "Multiple module maps found for target \(sourceModule.name): \(customModuleMapPath), \(generatedFiles.moduleMaps.map(\.pathString).joined(separator: ", "))"
                    )
                } else if generatedFiles.moduleMaps.count > 1 {
                    moduleMapFileContents = nil
                    moduleMapPath = nil
                    pifBuilder.observabilityScope.emit(
                        severity: .error,
                        message: "Multiple module maps found for target \(sourceModule.name): \(generatedFiles.moduleMaps.map(\.pathString).joined(separator: ", "))"
                    )
                } else {
                    moduleMapFileContents = nil
                    moduleMapPath = pluginGeneratedModuleMapPath
                    impartedSettings[.OTHER_CFLAGS] = ["-fmodule-map-file=\(pluginGeneratedModuleMapPath)", "$(inherited)"]
                    impartedSettings[.OTHER_SWIFT_FLAGS] = ["-Xcc", "-fmodule-map-file=\(pluginGeneratedModuleMapPath)", "$(inherited)"]
                }
            } else {
                switch sourceModule.moduleMapType {
                case nil, .some(.none):
                    // No modulemap, no action required.
                    moduleMapFileContents = nil
                    moduleMapPath = nil
                    break
                case .custom(let customModuleMapPath):
                    moduleMapFileContents = nil
                    moduleMapPath = customModuleMapPath.pathString
                    // We don't need to generate a modulemap, but we should explicitly impart it on dependents,
                    // even if it will appear in search paths. See: https://github.com/swiftlang/swift-package-manager/issues/9290
                    impartedSettings[.OTHER_CFLAGS] = ["-fmodule-map-file=\(customModuleMapPath)", "$(inherited)"]
                    impartedSettings[.OTHER_SWIFT_FLAGS] = ["-Xcc", "-fmodule-map-file=\(customModuleMapPath)", "$(inherited)"]
                case .umbrellaHeader(let path):
                    log(.debug, "\(package.name).\(sourceModule.name) generated umbrella header")
                    moduleMapFileContents = """
                    module \(sourceModule.c99name) {
                    umbrella header "\(path.escapedPathString)"
                    export *
                    }
                    """
                    let generatedModuleMapPath = try RelativePath(validating:"$(GENERATED_MODULEMAP_DIR)/\(sourceModule.name).modulemap").pathString
                    moduleMapPath = generatedModuleMapPath
                    // Pass the path of the module map up to all direct and indirect clients.
                    impartedSettings[.OTHER_CFLAGS] = ["-fmodule-map-file=\(generatedModuleMapPath)", "$(inherited)"]
                    impartedSettings[.OTHER_SWIFT_FLAGS] = ["-Xcc", "-fmodule-map-file=\(generatedModuleMapPath)", "$(inherited)"]
                case .umbrellaDirectory(let path):
                    log(.debug, "\(package.name).\(sourceModule.name) generated umbrella directory")
                    moduleMapFileContents = """
                    module \(sourceModule.c99name) {
                    umbrella "\(path.escapedPathString)"
                    export *
                    }
                    """
                    let generatedModuleMapPath = try RelativePath(validating:"$(GENERATED_MODULEMAP_DIR)/\(sourceModule.name).modulemap").pathString
                    moduleMapPath = generatedModuleMapPath
                    // Pass the path of the module map up to all direct and indirect clients.
                    impartedSettings[.OTHER_CFLAGS] = ["-fmodule-map-file=\(generatedModuleMapPath)", "$(inherited)"]
                    impartedSettings[.OTHER_SWIFT_FLAGS] = ["-Xcc", "-fmodule-map-file=\(generatedModuleMapPath)", "$(inherited)"]
                }
            }
        }

        // Module aliases apply to every variant of the module, including the dynamic library variant.
        if let aliases = sourceModule.moduleAliases {
            // Format each entry as "original_name=alias"
            let list = aliases.map { $0.0 + "=" + $0.1 }
            settings[.SWIFT_MODULE_ALIASES] = list.isEmpty ? nil : list
        }

        if desiredModuleType == .dynamicLibrary {
            settings.configureDynamicSettings(
                product: nil,
                productName: sourceModule.name,
                targetName: sourceModule.name,
                packageIdentity: package.identity,
                packageName: sourceModule.packageName,
                createDylibForDynamicProducts: pifBuilder.createDylibForDynamicProducts,
                installPath: "/usr/local/lib",
                delegate: pifBuilder.delegate,
            )
        } else {
            settings[.TARGET_NAME] = sourceModule.name
            settings[.PRODUCT_NAME] = "$(TARGET_NAME)"
            settings[.PRODUCT_MODULE_NAME] = sourceModule.c99name
            settings[.PRODUCT_BUNDLE_IDENTIFIER] = "\(self.package.identity).\(sourceModule.name)"
                .spm_mangledToBundleIdentifier()
            settings[.GENERATE_PRELINK_OBJECT_FILE] = "NO"
            settings[.STRIP_INSTALLED_PRODUCT] = "NO"

            settings[.SWIFT_PACKAGE_NAME] = sourceModule.packageName

            // On Windows, disable static linking mode when this module is a dependency of a dynamic library,
            // or conditionally disable it when this module is a dependency of an automatic libray which can
            // be promoted to dynamic. This ensures the module is compiled correctly for linking into a
            // dynamic library.
            if self.modulesInDynamicLibraries.contains(sourceModule.name) {
                settings[.SWIFT_COMPILE_FOR_STATIC_LINKING, .windows] = "NO"
            }

            if let promotableProductTargetIds = self.modulesInPromotableAutomaticLibraries[sourceModule.name] {
                settings[
                    .SWIFT_DISABLE_COMPILATION_FOR_STATIC_LINKING_WHEN_ANY_TARGET_IS_PROMOTED_TO_DYNAMIC,
                    .windows
                ] = promotableProductTargetIds.map(\.value).sorted()
            }

            // This entrypoint is only used for the testable variant of executable and macro targets. The primary PIF generation
            // for executables is in makeMainModuleProduct.
            if desiredModuleType == .executable {
                // Tell the Swift compiler to produce an alternate entry point rather than the standard `_main` entry
                // point`,
                // so that we can link one or more testable executable modules together into a single test bundle.
                // This allows the test bundle to treat the executable as if it were any regular library module,
                // and will have access to all symbols except the main entry point its.
                settings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                    $0.append(contentsOf: ["-Xfrontend", "-entry-point-function-name"])
                    $0.append(contentsOf: ["-Xfrontend", "\(sourceModule.c99name)_main"])
                }

                // We have to give each target a unique name.
                settings[.TARGET_NAME] = sourceModule.name + targetSuffix.uniqueDescription(forName: sourceModule.name)

                // Redirect the built executable into a separate directory so it won't conflict with the real one.
                settings[.TARGET_BUILD_DIR] = "$(TARGET_BUILD_DIR)/ExecutableModules"

                // on windows modules are libraries, so we need to add a search path so the linker finds them
                impartedSettings[.LIBRARY_SEARCH_PATHS, .windows] = ["$(inherited)", "$(TARGET_BUILD_DIR)/ExecutableModules"]

                // If the executable is promoted to a non-executable PIF product (e.g. a Swift Playgrounds
                // application), the product target installs the Swift module itself, so suppress this testable
                // variant's copy to avoid both writing BUILT_PRODUCTS_DIR/<module>.swiftmodule, which produces
                // a build error of "Multiple commands produce...".
                let productInstallsOwnModule = self.package.products.contains { product in
                    guard product.isMainModuleProduct,
                          product.mainModule?.name == sourceModule.name,
                          [.executable, .snippet].contains(product.type) else {
                        return false
                    }
                    let pifType = pifBuilder.delegate.customProductType(forExecutable: product.underlying) ?? .executable
                    return pifType != .executable
                }
                if productInstallsOwnModule {
                    settings[.SWIFT_INSTALL_MODULE] = "NO"
                }
            }

            // We mark in the PIF that we are intentionally not offering a dynamic target here,
            // so we can emit a diagnostic if it is being requested by Swift Build.
            if !self.shouldOfferDynamicTarget(sourceModule.name) {
                settings[.PACKAGE_TARGET_NAME_CONFLICTS_WITH_PRODUCT_NAME] = "YES"
            }

            // We are setting this instead of `LD_DYLIB_INSTALL_NAME` because `mh_object` files
            // don't actually have install names, so we should not pass an install name to the linker.
            settings[.TAPI_DYLIB_INSTALL_NAME] = sourceModule.name
        }

        settings[.PACKAGE_RESOURCE_TARGET_KIND] = "regular"
        if let moduleMapFileContents {
            settings[.MODULEMAP_FILE_CONTENTS] = moduleMapFileContents
        }
        if let moduleMapPath {
            settings[.MODULEMAP_PATH] = moduleMapPath
        }
        settings[.DEFINES_MODULE] = "YES"

        // Settings for text-based API.
        // Due to rdar://78331694 (Cannot use TAPI for packages in contexts where we need to code-sign (e.g. apps))
        // we are only enabling TAPI in `configureSourceModuleBuildSettings`, if desired.
        settings[.SUPPORTS_TEXT_BASED_API] = "NO"

        // If the module includes C headers, we set up the HEADER_SEARCH_PATHS setting appropriately.
        var headerSearchPaths: [AbsolutePath] = []
        if let includeDirAbsPath = sourceModule.includeDirAbsolutePath {
            headerSearchPaths.append(includeDirAbsPath)
        }

        if !headerSearchPaths.isEmpty {
            // Let the target itself find its own headers.
            settings[.HEADER_SEARCH_PATHS] = headerSearchPaths.map(\.pathString) + ["$(inherited)"]
            for path in headerSearchPaths {
                log(.debug, indent: 1, "Added '\(path)' to HEADER_SEARCH_PATHS")
            }

            // Also propagate this search path to all direct and indirect clients.
            impartedSettings[.HEADER_SEARCH_PATHS] = headerSearchPaths.map(\.pathString) + ["$(inherited)"]
            for path in headerSearchPaths {
                log(.debug, indent: 1, "Added '\(path)' to imparted HEADER_SEARCH_PATHS")
            }
        }

        // A mixed-language target's Objective-C sources may import its own Swift-generated header, which is emitted into `$(GENERATED_MODULEMAP_DIR)`.
        if sourceModule.usesSwift && (sourceModule.isMixedLanguageModule || !generatedFiles.moduleMaps.isEmpty) {
            settings[.HEADER_SEARCH_PATHS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                $0.append("$(GENERATED_MODULEMAP_DIR)")
            }
        }

        // Additional settings for the linker.
        let enableDuplicateLinkageCulling = UserDefaults.standard.bool(
            forKey: "IDESwiftPackagesEnableDuplicateLinkageCulling",
            defaultValue: true
        )
        if enableDuplicateLinkageCulling {
            impartedSettings[.LD_WARN_DUPLICATE_LIBRARIES] = "NO"
        }
        self.addCxxStandardLibraryLinkSettings(for: sourceModule, to: &impartedSettings)
        // This should be only for dynamic targets, but that isn't possible today.
        // Improvement is tracked by rdar://77403529 (Only impart `PackageFrameworks` search paths to clients of dynamic
        // package targets and products).
        impartedSettings[.FRAMEWORK_SEARCH_PATHS] = ["$(BUILT_PRODUCTS_DIR)/PackageFrameworks", "$(inherited)"]
        log(
            .debug,
            indent: 1,
            "Added '\(impartedSettings[.FRAMEWORK_SEARCH_PATHS]!)' to imparted FRAMEWORK_SEARCH_PATHS"
        )

        // Set the appropriate language versions.
        settings[.SWIFT_VERSION] = sourceModule.packageSwiftLanguageVersion(manifest: packageManifest)
        settings[.GCC_C_LANGUAGE_STANDARD] = sourceModule.cLanguageStandard
        settings[.CLANG_CXX_LANGUAGE_STANDARD] = sourceModule.cxxLanguageStandard
        settings[.SWIFT_ENABLE_BARE_SLASH_REGEX] = "NO"

        // Create a group for the target's source files.
        //
        // For now we use an absolute path for it, but we should really make it be container-relative,
        // since it's always inside the package directory.
        //
        // By default (for historical reasons) we resolve symbolic links,
        // otherwise there will be a mismatch between the paths some indexing clients are using for
        // Swift Build queries, and what paths Swift Build uses in its build description; such a
        // mismatch would result in the index service failing to get compiler arguments for source
        // files of the target.
        //
        // If a client is using `--experimental-skip-resolving-package-paths`, the path is used
        // as-is.
        //
        // Ideally, we could get all known clients to use one mode or the other, but the migration story
        // is tricky.
        let sourceDirGroupPath =
            pifBuilder.shouldPreserveSymlinks
            ? sourceModule.sourceDirAbsolutePath
            : (try! resolveSymlinks(sourceModule.sourceDirAbsolutePath))
        let targetSourceFileGroupKeyPath = self.project.mainGroup.addGroup { id in
            ProjectModel.Group(
                id: id,
                path: sourceDirGroupPath.pathString,
                pathBase: .absolute
            )
        }
        do {
            let targetSourceFileGroup = self.project.mainGroup[keyPath: targetSourceFileGroupKeyPath]
            log(.debug, indent: 1, "Added source file group '\(targetSourceFileGroup.path)'")
        }

        // Add a source file reference for each of the source files,
        // and also an indexable-file URL for each one.
        //
        // Symlinks should be resolved externally.
        var indexableFileURLs: [SourceControlURL] = []
        var sourceFileGroup = self.project.mainGroup[keyPath: targetSourceFileGroupKeyPath]
        var moduleTargetForSources = self.project[keyPath: sourceModuleTargetKeyPath]
        for sourcePath in sourceModule.sourceFileRelativePaths {
            let sourceFileRef = sourceFileGroup.addFileReference { id in
                FileReference(id: id, path: sourcePath.pathString, pathBase: .groupDir)
            }
            moduleTargetForSources.addSourceFile { id in
                BuildFile(id: id, fileRef: sourceFileRef)
            }
            indexableFileURLs.append(
                SourceControlURL(fileURLWithPath: sourceModule.sourceDirAbsolutePath.appending(sourcePath))
            )
            log(.debug, indent: 2, "Added source file '\(sourcePath)'")
        }
        for resource in sourceModule.resources {
            log(.debug, indent: 2, "Added resource file '\(resource.path)'")
            indexableFileURLs.append(SourceControlURL(fileURLWithPath: resource.path))
        }

        let headerFiles = OrderedSet(sourceModule.headerFileAbsolutePaths + generatedFiles.headers)

        // Add the header files with project visibility for the purpose of exposing them
        // for symbol graph generation. For non-swift API that will be done using TAPI and
        // a build setting to instruct it to use project visible header files. In the future
        // it may be possible to add public header files with public header visibility.
        for headerPath in headerFiles {
            let headerFileRef = sourceFileGroup
                .addFileReference { id in
                    FileReference(id: id, path: headerPath.pathString, pathBase: .absolute)
                }

            moduleTargetForSources.common.withHeadersBuildPhase { phase in
                phase.common.addBuildFile { id in
                    BuildFile(id: id, fileRef: headerFileRef)
                    // headerVisibility: nil (omitted) = "project" visibility
                }
            }
        }

        let doccCatalogs = sourceModule.underlying.doccCatalogPaths

        // Add any additional source files emitted by custom build commands.
        for path in generatedFiles.sources {
            let sourceFileRef = sourceFileGroup.addFileReference { id in
                FileReference(id: id, path: path.pathString, pathBase: .absolute)
            }
            moduleTargetForSources.addSourceFile { id in
                BuildFile(id: id, fileRef: sourceFileRef)
            }
            log(.debug, indent: 2, "Added generated source file '\(path)'")
        }
        self.project.mainGroup[keyPath: targetSourceFileGroupKeyPath] = sourceFileGroup
        self.project[keyPath: sourceModuleTargetKeyPath] = moduleTargetForSources

        if let resourceBundle = resourceBundleName {
            impartedSettings[.EMBED_PACKAGE_RESOURCE_BUNDLE_NAMES] = ["$(inherited)", resourceBundle]
            settings[.PACKAGE_RESOURCE_BUNDLE_NAME] = resourceBundle
            settings[.COREML_CODEGEN_LANGUAGE] = sourceModule.usesSwift ? "Swift" : "Objective-C"
            settings[.COREML_COMPILER_CONTAINER] = "swift-package"
        }

        if sourceModule.usesSwift {
            // Leave an explicit indicator regarding whether we are generating a Bundle.module accessor.
            // This will be read by the #bundle macro defined in Foundation.
            if !shouldGenerateBundleAccessor {
                // No resources, so explicitly indicate that.
                // #bundle will then produce an error about there being no resources.
                settings[.SWIFT_ACTIVE_COMPILATION_CONDITIONS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) { $0.append("SWIFT_MODULE_RESOURCE_BUNDLE_UNAVAILABLE") }
            } else if !(resourceBundleName?.isEmpty ?? true) {
                // We have an explicit resource bundle via Bundle.module.
                // #bundle should call into that.
                settings[.SWIFT_ACTIVE_COMPILATION_CONDITIONS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) { $0.append("SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE") }
            } // else we won't set either of those and just let #bundle point to the same bundle as the source code.
        }

        if desiredModuleType == .macro {
            settings[.SWIFT_IMPLEMENTS_MACROS_FOR_MODULE_NAMES] = [sourceModule.c99name]
            settings[.SUPPORTED_PLATFORMS] = ["$(HOST_PLATFORM)"]

            // Don't install the Swift module when building the macro executable, lest it conflict with the testable variant.
            // The contents of the testable variant's module will exactly match the binary linked by dependencies (test targets).
            settings[.SWIFT_INSTALL_MODULE] = "NO"
        }
        if sourceModule.type == .macro {
            settings[.SKIP_BUILDING_DOCUMENTATION] = "YES"
        }

        sourceModule.addParseAsLibrarySettings(to: &settings, toolsVersion: package.manifest.toolsVersion, fileSystem: pifBuilder.fileSystem)

        // Handle the target's dependencies (but only link against them if needed).
        let shouldLinkProduct = (desiredModuleType == .dynamicLibrary) || (desiredModuleType == .macro)
        var moduleTarget = self.project[keyPath: sourceModuleTargetKeyPath]
        let moduleMainProducts = self.package.products.filter(\.isMainModuleProduct)
        sourceModule.recursivelyTraverseTransitiveLinkageDependencies(
            includeDependenciesOfMacros: [],
            toolsVersion: self.package.manifest.toolsVersion
        ) { dependency, dependencyPlatformFilters in
            switch dependency {
            case .module(let moduleDependency, _):
                // This assertion is temporarily disabled since we may see targets from
                // _other_ packages, but this should be resolved; see rdar://95467710.
                /* assert(moduleDependency.packageName == self.package.name) */

                switch moduleDependency.type {
                case .executable, .snippet:
                    // Always depend on product of executable targets (if available).
                    // FIXME: Maybe we should we do this at the libSwiftPM level.
                    if let product = moduleDependency
                        .productRepresentingDependencyOfBuildPlugin(in: moduleMainProducts)
                    {
                        moduleTarget.common.addDependency(
                            on: product.pifTargetGUID,
                            platformFilters: dependencyPlatformFilters,
                            linkProduct: false
                        )
                        log(.debug, indent: 1, "Added dependency on product '\(product.pifTargetGUID)'")
                    } else {
                        log(
                            .debug,
                            indent: 1,
                            "Could not find a build plugin product to depend on for target '\(moduleDependency.pifTargetGUID)'"
                        )
                    }

                case .binary:
                    guard let binaryModule = moduleDependency.underlying as? BinaryModule else {
                        log(.error, "'\(moduleDependency.name)' is a binary dependency, but its underlying module was not")
                        break
                    }
                    let binaryReference = self.binaryGroup.addFileReference { id in
                        return Self.createBinaryModuleFileReference(binaryModule, id: id)
                    }
                    if shouldLinkProduct {
                        moduleTarget.addLibrary { id in
                            BuildFile(
                                id: id,
                                fileRef: binaryReference,
                                platformFilters: dependencyPlatformFilters,
                                codeSignOnCopy: true,
                                removeHeadersOnCopy: true
                            )
                        }
                    } else {
                        // If we are producing a single ".o", don't link binaries since they
                        // could be static which would cause them to become part of the ".o".
                        moduleTarget.addResourceFile { id in
                            BuildFile(
                                id: id,
                                fileRef: binaryReference,
                                platformFilters: dependencyPlatformFilters
                            )
                        }
                    }
                    log(.debug, indent: 1, "Added use of binary library '\(moduleDependency.path)'")

                case .plugin:
                    let dependencyGUID = moduleDependency.pifTargetGUID
                    moduleTarget.common.addDependency(
                        on: dependencyGUID,
                        platformFilters: dependencyPlatformFilters,
                        linkProduct: false
                    )
                    log(.debug, indent: 1, "Added use of plugin target '\(dependencyGUID)'")

                case .custom:
                    moduleTarget.common.addDependency(
                        on: moduleDependency.pifTargetGUID,
                        platformFilters: dependencyPlatformFilters,
                        linkProduct: false
                    )
                    log(.debug, indent: 1, "Added use of custom target '\(moduleDependency.pifTargetGUID)'")

                case .library, .test, .macro, .systemModule, .prebuilt:
                    moduleTarget.common.addDependency(
                        on: moduleDependency.pifTargetGUID,
                        platformFilters: dependencyPlatformFilters,
                        linkProduct: shouldLinkProduct
                    )
                    log(
                        .debug,
                        indent: 1,
                        "Added \(shouldLinkProduct ? "linked " : "")dependency on target '\(moduleDependency.pifTargetGUID)'"
                    )
                }

            case .product(let productDependency, _):
                // Do not add a dependency for binary-only executable products since they are not part of the build.
                if productDependency.isBinaryOnlyExecutableProduct {
                    return
                }

                if !pifBuilder.delegate.shouldSuppressProductDependency(
                    product: productDependency.underlying,
                    buildSettings: &settings
                ) {
                    let shouldLinkProduct = shouldLinkProduct && productDependency.isLinkable

                    moduleTarget.common.addDependency(
                        on: productDependency.pifTargetGUID,
                        platformFilters: dependencyPlatformFilters,
                        linkProduct: shouldLinkProduct
                    )
                    log(
                        .debug,
                        indent: 1,
                        "Added \(shouldLinkProduct ? "linked " : "")dependency on product '\(productDependency.pifTargetGUID)'"
                    )
                }
            }
        }
        self.project[keyPath: sourceModuleTargetKeyPath] = moduleTarget

        // Custom source module build settings, if any.
        pifBuilder.delegate.configureSourceModuleBuildSettings(sourceModule: sourceModule, settings: &settings)

        applyPackageCompatibilityWorkarounds(for: sourceModule, to: &settings)

        // Until this point the build settings for the target have been the same between debug and release
        // configurations.
        // The custom manifest settings might cause them to diverge.
        var debugSettings = settings
        var releaseSettings = settings

        let allBuildSettings = try sourceModule.computeAllBuildSettings(observabilityScope: pifBuilder.observabilityScope, forRemotePackage: pifBuilder.delegate.isRemote)

        // Apply target-specific build settings defined in the manifest.
        allBuildSettings.apply(to: &debugSettings, for: .debug)
        allBuildSettings.apply(to: &releaseSettings, for: .release)

        // Set the **imparted** settings, which are ones that clients (both direct and indirect ones) use.
        // For instance, given targets A, B, C with the following dependency graph:
        //
        //   A (executable) -> B (dynamicLibrary) -> C (objectFile)
        //
        // An imparted build setting on C will propagate back to both B and A.
        // FIXME: -rpath should not be given if -static is
        var rpaths: [String] = impartedSettings[.LD_RUNPATH_SEARCH_PATHS] ?? []
        if pifBuilder.addLocalRpaths != .never {
            rpaths.append("$(RPATH_ORIGIN)")
            if pifBuilder.addLocalRpaths == .always {
                impartedSettings[.LD_RUNPATH_SEARCH_PATHS] = rpaths + ["$(inherited)"]
            }
        }

        var impartedDebugSettings = impartedSettings
        if pifBuilder.addLocalRpaths != .never {
            // FIXME: Why is this rpath only added to the debug config? We should investigate reworking this.
            rpaths.append("$(BUILT_PRODUCTS_DIR)/PackageFrameworks")
            impartedDebugSettings[.LD_RUNPATH_SEARCH_PATHS] = rpaths + ["$(inherited)"]
        }
        var impartedReleaseSettings = impartedSettings

        // Apply the imparted settings declared in the manifest, which may differ per configuration.
        allBuildSettings.applyImparted(to: &impartedDebugSettings, for: .debug)
        allBuildSettings.applyImparted(to: &impartedReleaseSettings, for: .release)

        var moduleTargetForConfigs = self.project[keyPath: sourceModuleTargetKeyPath]
        moduleTargetForConfigs.common.addBuildConfig { id in
            BuildConfig(
                id: id,
                name: "Debug",
                settings: debugSettings,
                impartedBuildSettings: impartedDebugSettings
            )
        }
        moduleTargetForConfigs.common.addBuildConfig { id in
            BuildConfig(
                id: id,
                name: "Release",
                settings: releaseSettings,
                impartedBuildSettings: impartedReleaseSettings
            )
        }
        self.project[keyPath: sourceModuleTargetKeyPath] = moduleTargetForConfigs

        // Collect linked binaries.
        let linkedPackageBinaries: [PackagePIFBuilder.LinkedPackageBinary] = sourceModule.dependencies.compactMap {
            PackagePIFBuilder.LinkedPackageBinary(dependency: $0)
        }

        let productOrModuleType: PackagePIFBuilder.ModuleOrProductType = if desiredModuleType == .dynamicLibrary {
            pifBuilder.createDylibForDynamicProducts ? .dynamicLibrary : .framework
        } else if desiredModuleType == .macro {
            .macro
        } else {
            .module
        }

        // The input files of any build tool plugin commands (which may live outside the target
        // directory).
        let buildToolPluginInputs = Set(
            (pifBuilder.buildToolPluginResultsByTargetName[sourceModule.name] ?? [])
                .flatMap(\.buildCommands)
                .flatMap(\.inputPaths)
        )

        let moduleOrProduct = PackagePIFBuilder.ModuleOrProduct(
            type: productOrModuleType,
            name: sourceModule.name,
            moduleName: sourceModule.c99name,
            pifTarget: .target(self.project[keyPath: sourceModuleTargetKeyPath]),
            indexableFileURLs: indexableFileURLs,
            headerFiles: Set(headerFiles.contents),
            buildToolPluginInputs: buildToolPluginInputs,
            doccCatalogs: doccCatalogs,
            linkedPackageBinaries: linkedPackageBinaries,
            swiftLanguageVersion: sourceModule.packageSwiftLanguageVersion(manifest: packageManifest),
            declaredPlatforms: self.declaredPlatforms,
            deploymentTargets: self.deploymentTargets,
            toolsVersion: pifBuilder.packageManifest.toolsVersion
        )

        return (moduleOrProduct, resourceBundleName)
    }

    func addCxxStandardLibraryLinkSettings(
        for module: ResolvedModule,
        to settings: inout ProjectModel.BuildSettings
    ) {
        guard module.isCxx else { return }

        for platform in ProjectModel.BuildSettings.Platform.allCases {
            let standardLibraryFlag: String
            switch platform {
                case .macOS, .macCatalyst, .iOS, .watchOS, .tvOS, .xrOS, .driverKit, .freebsd:
                    // darwin & freebsd
                    standardLibraryFlag = "-lc++"
                case .android, .linux, .wasi, .openbsd:
                    standardLibraryFlag = "-lstdc++"
                case .windows, ._iOSDevice:
                    continue
            }
            settings[.OTHER_LDFLAGS, platform].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                $0.append(standardLibraryFlag)
            }
        }
    }

    private func applyPackageCompatibilityWorkarounds(for sourceModule: ResolvedModule, to settings: inout BuildSettings) {
        // Package specific compatibility workarounds. Don't add to these without a very good reason!

        // swift-corelibs-foundation is unique in that it builds minimal stubs of XCTest/Testing to avoid introducing dependency
        // cycles in the toolchain components. When building for Windows, we need to apply a workaround so they export symbols from the tests
        // dll for the test runner to reference. The native build system didn't hit this edge case because
        // it statically linked the test content into the runner.
        // These targets should be able to set a manifest property indicating their symbols should be exported,
        // at which point we should remove this workaround.
        if sourceModule.packageName == "swift_corelibs_foundation" && ["XCTest", "Testing"].contains(sourceModule.name) {
            settings[.SWIFT_COMPILE_FOR_STATIC_LINKING] = "NO"
            log(.warning, "Applying swift-corelibs-foundation test library stubs linkage package compatibility workaround")
        }
    }

    // MARK: - System Library Targets

    mutating func makeSystemLibraryModule(_ resolvedSystemLibrary: PackageGraph.ResolvedModule) throws {
        precondition(resolvedSystemLibrary.type == .systemModule)
        let systemLibrary = resolvedSystemLibrary.underlying as! SystemLibraryModule

        // Create an aggregate PIF target (which doesn't have an actual product).
        let systemLibraryTargetKeyPath = try self.project.addAggregateTarget { _ in
            ProjectModel.AggregateTarget(
                id: resolvedSystemLibrary.pifTargetGUID,
                name: resolvedSystemLibrary.name
            )
        }
        do {
            let systemLibraryTarget = self.project[keyPath: systemLibraryTargetKeyPath]
            log(
                .debug,
                "Created aggregate target '\(systemLibraryTarget.id)' with name '\(systemLibraryTarget.name)'"
            )
        }

        let settings: ProjectModel.BuildSettings = self.package.underlying.packageBaseBuildSettings
        let pkgConfig = try systemLibrary.pkgConfig(
            package: self.package,
            pkgConfigDirectories: self.pifBuilder.pkgConfigDirectories,
            fileSystem: self.pifBuilder.fileSystem,
            observabilityScope: pifBuilder.observabilityScope
        )

        // Impart the header search path to all direct and indirect clients.
        var impartedSettings = ProjectModel.BuildSettings()
        impartedSettings[.OTHER_CFLAGS] = ["-fmodule-map-file=\(systemLibrary.modulemapFileAbsolutePath)"] +
            pkgConfig.cFlags.prepending("$(inherited)")
        impartedSettings[.OTHER_LDFLAGS] = pkgConfig.libs.prepending("$(inherited)")
        impartedSettings[.OTHER_SWIFT_FLAGS] = ["-Xcc"] + impartedSettings[.OTHER_CFLAGS]!
        log(.debug, indent: 1, "Added '\(systemLibrary.path.pathString)' to imparted HEADER_SEARCH_PATHS")

        self.project[keyPath: systemLibraryTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(
                id: id,
                name: "Debug",
                settings: settings,
                impartedBuildSettings: impartedSettings
            )
        }
        self.project[keyPath: systemLibraryTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(
                id: id,
                name: "Release",
                settings: settings,
                impartedBuildSettings: impartedSettings
            )
        }
        // FIXME: Should we also impart linkage?

        let systemModule = PackagePIFBuilder.ModuleOrProduct(
            type: .module,
            name: resolvedSystemLibrary.name,
            moduleName: resolvedSystemLibrary.c99name,
            pifTarget: .aggregate(self.project[keyPath: systemLibraryTargetKeyPath]),
            indexableFileURLs: [],
            headerFiles: [],
            linkedPackageBinaries: [],
            swiftLanguageVersion: nil,
            declaredPlatforms: self.declaredPlatforms,
            deploymentTargets: self.deploymentTargets,
            toolsVersion: pifBuilder.packageManifest.toolsVersion
        )
        self.builtModulesAndProducts.append(systemModule)
    }

    mutating func makeCustomTarget(_ resolvedTarget: PackageGraph.ResolvedModule) throws {
        let customTargetKeyPath = try self.project.addAggregateTarget { _ in
            ProjectModel.AggregateTarget(
                id: resolvedTarget.pifTargetGUID,
                name: resolvedTarget.name
            )
        }
        do {
            let customTarget = self.project[keyPath: customTargetKeyPath]
            log(
                .debug,
                "Created aggregate target '\(customTarget.id)' with name '\(customTarget.name)'"
            )
        }

        let allBuildSettings = try resolvedTarget.computeAllBuildSettings(observabilityScope: pifBuilder.observabilityScope, forRemotePackage: pifBuilder.delegate.isRemote)

        let buildSettings = self.package.underlying.packageBaseBuildSettings
        var debugSettings = buildSettings
        var releaseSettings = buildSettings
        let impartedSettings = BuildSettings()
        var debugImpartedSettings = impartedSettings
        var releaseImpartedSettings = impartedSettings

        allBuildSettings.apply(to: &debugSettings, for: .debug)
        allBuildSettings.apply(to: &releaseSettings, for: .release)
        allBuildSettings.applyImparted(to: &debugImpartedSettings, for: .debug)
        allBuildSettings.applyImparted(to: &releaseImpartedSettings, for: .release)

        self.project[keyPath: customTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(id: id, name: "Debug", settings: debugSettings, impartedBuildSettings: debugImpartedSettings)
        }
        self.project[keyPath: customTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(id: id, name: "Release", settings: releaseSettings, impartedBuildSettings: releaseImpartedSettings)
        }

        var buildProducts: [String : [(FileReference, Set<ProjectModel.PlatformFilter>)]] = [:]
        if let pluginResults = pifBuilder.buildToolPluginResultsByTargetName[resolvedTarget.name] {
            for pluginResult in pluginResults {
                for command in pluginResult.buildCommands {
                    addBuildToolCommand(command, to: customTargetKeyPath)
                }

                for buildProduct in resolvedTarget.underlying.buildProducts {
                    let file = resolveBuildToolVariables(buildProduct.path.pathString)
                    let fileRef = self.binaryGroup.addFileReference { id in
                        FileReference(id: id, path: file)
                    }

                    let platforms = buildProduct.conditions.toPlatformFilter(toolsVersion: package.manifest.toolsVersion)

                    buildProducts[buildProduct.subDir?.pathString ?? "", default: []].append((fileRef, platforms))
                }
            }
        }

        for dependency in resolvedTarget.dependencies {
            switch dependency {
            case .module(let module, let conditions):
                let platformFilters = conditions.toPlatformFilter(toolsVersion: package.manifest.toolsVersion)
                self.project[keyPath: customTargetKeyPath].common.addDependency(
                    on: module.pifTargetGUID, platformFilters: platformFilters
                )
            case .product(let product, let conditions):
                let platformFilters = conditions.toPlatformFilter(toolsVersion: package.manifest.toolsVersion)
                self.project[keyPath: customTargetKeyPath].common.addDependency(
                    on: product.pifTargetGUID, platformFilters: platformFilters
                )
            }
        }

        if !buildProducts.isEmpty {
            for subDir in buildProducts.keys {
                self.project[keyPath: customTargetKeyPath].common.addCopyFilesBuildPhase { id in
                    var phase = ProjectModel.CopyFilesBuildPhase(common: .init(id: id), destinationSubfolder: .builtProductsDir, destinationSubpath: subDir)

                    for buildProduct in buildProducts[subDir] ?? [] {
                        phase.common.addBuildFile { id in
                            BuildFile(id: id, fileRef: buildProduct.0, platformFilters: buildProduct.1)
                        }
                    }

                    return phase
                }
            }
        }

        let customPIFTarget = PackagePIFBuilder.ModuleOrProduct(
            type: .module,
            name: resolvedTarget.name,
            moduleName: nil,
            pifTarget: .aggregate(self.project[keyPath: customTargetKeyPath]),
            indexableFileURLs: [],
            headerFiles: [],
            linkedPackageBinaries: [],
            swiftLanguageVersion: nil,
            declaredPlatforms: self.declaredPlatforms,
            deploymentTargets: self.deploymentTargets,
            toolsVersion: pifBuilder.packageManifest.toolsVersion
        )
        self.builtModulesAndProducts.append(customPIFTarget)
    }

    mutating func makePrebuiltTarget(_ resolvedPrebuilt: PackageGraph.ResolvedModule) throws {
        guard let prebuiltTarget = resolvedPrebuilt.underlying as? PrebuiltTarget else {
            fatalError("Not a prebuilt target")
        }

        guard let host = PackageModel.Platform.prebuiltsHost else {
            fatalError("Host platform is nil")
        }

        let prebuiltTargetKeyPath = try self.project.addAggregateTarget { _ in
            ProjectModel.AggregateTarget(
                id: resolvedPrebuilt.pifTargetGUID,
                name: resolvedPrebuilt.name
            )
        }
        do {
            let prebuiltLibraryTarget = self.project[keyPath: prebuiltTargetKeyPath]
            log(
                .debug,
                "Created aggregate target '\(prebuiltLibraryTarget.id)' with name '\(prebuiltLibraryTarget.name)'"
            )
        }

        let allBuildSettings = try resolvedPrebuilt.computeAllBuildSettings(observabilityScope: pifBuilder.observabilityScope, forRemotePackage: pifBuilder.delegate.isRemote)

        let buildSettings = self.package.underlying.packageBaseBuildSettings
        var debugSettings = buildSettings
        var releaseSettings = buildSettings
        let impartedSettings = BuildSettings()
        var debugImpartedSettings = impartedSettings
        var releaseImpartedSettings = impartedSettings

        allBuildSettings.apply(to: &debugSettings, for: .debug)
        allBuildSettings.apply(to: &releaseSettings, for: .release)
        allBuildSettings.applyImparted(to: &debugImpartedSettings, for: .debug)
        allBuildSettings.applyImparted(to: &releaseImpartedSettings, for: .release)

        self.project[keyPath: prebuiltTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(id: id, name: "Debug", settings: debugSettings, impartedBuildSettings: debugImpartedSettings)
        }
        self.project[keyPath: prebuiltTargetKeyPath].common.addBuildConfig { id in
            BuildConfig(id: id, name: "Release", settings: releaseSettings, impartedBuildSettings: releaseImpartedSettings)
        }

        // Add in the copy of the library file to the product dir
        let lib: String
        if host == .windows {
            lib = "\(prebuiltTarget.prebuilt.libraryName).lib"
        } else {
            lib = "lib\(prebuiltTarget.prebuilt.libraryName).a"
        }
        let libFile = prebuiltTarget.path.appending("lib").appending(lib)

        let fileRef = self.binaryGroup.addFileReference { id in
            FileReference(id: id, path: libFile.pathString)
        }

        self.project[keyPath: prebuiltTargetKeyPath].common.addCopyFilesBuildPhase { id in
            var phase = ProjectModel.CopyFilesBuildPhase(common: .init(id: id), destinationSubfolder: .builtProductsDir)

            phase.common.addBuildFile { id in
                BuildFile(id: id, fileRef: fileRef)
            }

            return phase
        }

        let prebuiltPIFTarget = PackagePIFBuilder.ModuleOrProduct(
            type: .module,
            name: resolvedPrebuilt.name,
            moduleName: nil,
            pifTarget: .aggregate(self.project[keyPath: prebuiltTargetKeyPath]),
            indexableFileURLs: [],
            headerFiles: [],
            linkedPackageBinaries: [],
            swiftLanguageVersion: nil,
            declaredPlatforms: self.declaredPlatforms,
            deploymentTargets: self.deploymentTargets,
            toolsVersion: pifBuilder.packageManifest.toolsVersion
        )
        self.builtModulesAndProducts.append(prebuiltPIFTarget)
    }
}
