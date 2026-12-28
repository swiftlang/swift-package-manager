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

public import protocol TSCBasic.FileSystem

public import struct Basics.AbsolutePath
public import struct Basics.SourceControlURL
public import struct Basics.Diagnostic
public import struct Basics.ObservabilityMetadata
public import class Basics.ObservabilityScope

public import class PackageModel.Manifest
public import class PackageModel.Package
public import class PackageModel.Product
public import struct PackageModel.Platform
public import struct PackageModel.PlatformVersion
public import enum PackageModel.PrebuiltsPlatform
public import struct PackageModel.Resource
public import struct PackageModel.PackageIdentity
public import enum PackageModel.ProductType
public import struct PackageModel.ToolsVersion

public import struct PackageGraph.ModulesGraph
public import struct PackageGraph.ResolvedModule
public import struct PackageGraph.ResolvedPackage

import struct SPMBuildCore.BuildParameters

public import enum SwiftBuild.ProjectModel

public typealias GUID = SwiftBuild.ProjectModel.GUID
typealias BuildFile = SwiftBuild.ProjectModel.BuildFile
typealias BuildConfig = SwiftBuild.ProjectModel.BuildConfig
typealias BuildSettings = SwiftBuild.ProjectModel.BuildSettings
typealias FileReference = SwiftBuild.ProjectModel.FileReference

/// A builder for generating the PIF object from a package.
public final class PackagePIFBuilder {
    let modulesGraph: ModulesGraph
    private let package: ResolvedPackage

    /// Contains the package declarative specification.
    let packageManifest: PackageModel.Manifest // FIXME: Can't we just use `package.manifest` instead? —— Paulo

    /// The built PIF project object.
    public var pifProject: ProjectModel.Project {
        assert(self._pifProject != nil, "Call build() method to build the PIF first")
        return self._pifProject!
    }

    private var _pifProject: ProjectModel.Project?

    /// Scope for logging informational debug messages (intended for developers, not end users).
    let observabilityScope: ObservabilityScope

    /// Logs an informational message (intended for developers, not end users).
    func log(
        _ severity: Diagnostic.Severity,
        _ message: String,
        sourceFile: StaticString = #fileID,
        sourceLine: UInt = #line
    ) {
        self.observabilityScope.logPIF(severity, message, sourceFile: sourceFile, sourceLine: sourceLine)
    }

    unowned let delegate: BuildDelegate

    public protocol BuildDelegate: AnyObject {
        /// Is this the root package?
        var isRootPackage: Bool { get }

        /// Is this a remote package?
        var isRemote: Bool { get }

        // TODO: Maybe move these 3-4 properties to the `PIFBuilder.PIFBuilderParameters` struct.

        /// If a pure Swift package is open in the workspace.
        var hostsOnlyPackages: Bool { get }

        /// Returns `true` if the package is managed by the user
        /// (i.e., the user is allowed to modify its sources, package structure, etc).
        var isUserManaged: Bool { get }

        /// Whether or not this package is required by *branch* or *revision*.
        var isBranchOrRevisionBased: Bool { get }

        /// For executables — only executables for now — we check to see if there is a
        /// custom package product type provider that can provide this information.
        func customProductType(forExecutable product: PackageModel.Product) -> ProjectModel.Target.ProductType?

        /// Returns all *device family* IDs for all SDK variants.
        func deviceFamilyIDs() -> Set<Int>

        /// Have packages referenced by this workspace build for *arm64e*
        /// when building for iOS devices, macOS, and visionOS.
        func shouldPackagesBuildForARM64e(platform: PackageModel.Platform) -> Bool

        /// Is the sandbox disabled for plug-in execution? It should be `false` by default.
        var isPluginExecutionSandboxingDisabled: Bool { get }

        /// Hook to customize the project-wide build settings.
        func configureProjectBuildSettings(_ buildSettings: inout ProjectModel.BuildSettings)

        /// Hook to customize source module build settings.
        func configureSourceModuleBuildSettings(
            sourceModule: PackageGraph.ResolvedModule,
            settings: inout ProjectModel.BuildSettings
        )

        /// Custom install path for the specified product, if any.
        func customInstallPath(product: PackageModel.Product) -> String?

        /// Custom product name for the specified framework product, if any.
        func customProductName(forFramework product: PackageModel.Product) -> String?

        /// Custom bundle identifier prefix for the specified framework product, if any.
        func customBundleIdentifierPrefix(forFramework product: PackageModel.Product) -> String?

        /// Custom library type for the specified product.
        func customLibraryType(product: PackageModel.Product) -> PackageModel.ProductType.LibraryType?

        /// Custom option for the specified platform.
        func customSDKOptions(forPlatform: PackageModel.Platform) -> [String]

        /// Create additional custom PIF targets after all targets have been built.
        func addCustomTargets(pifProject: inout ProjectModel.Project) throws -> [PackagePIFBuilder.ModuleOrProduct]

        /// Should we suppresses the specific product dependency, updating the provided build settings if necessary?
        /// The specified product may be in the same package or a different one.
        func shouldSuppressProductDependency(
            product: PackageModel.Product,
            buildSettings: inout ProjectModel.BuildSettings
        ) -> Bool

        /// Should we set the install path for a dynamic library/framework?
        func shouldSetInstallPathForDynamicLib(productName: String) -> Bool

        // FIXME: Let's try to replace `WritableKeyPath><_, Foo>` with `inout Foo` —— Paulo

        /// Provides additional configuration and files for the specified library product.
        func configureLibraryProduct(
            product: PackageModel.Product,
            project: inout ProjectModel.Project,
            target: WritableKeyPath<ProjectModel.Project, ProjectModel.Target>,
            additionalFiles: WritableKeyPath<ProjectModel.Group, ProjectModel.Group>
        )

        /// The design intention behind this is to set a value for `watchOS`, `tvOS`, and `visionOS`
        /// that "follows" the aligned iOS version if they are not explicitly set.
        ///
        /// Prior to this enhancement, it was common to find packages which worked perfectly fine on `watchOS`
        /// aside from the one issue where developers failed to specify the correct deployment target.
        ///
        /// See: rdar://144661020 (SwiftPM PIFBuilder — compute unset deployment targets).
        func suggestAlignedPlatformVersionGiveniOSVersion(platform: PackageModel.Platform, iOSVersion: PlatformVersion)
            -> String?

        /// Validates the specified macro fingerprint. Each remote package has a fingerprint.
        func validateMacroFingerprint(for macroModule: ResolvedModule) -> Bool

        /// Whether the build is for 32-bit iOS, which ends with iOS 10 and so needs a deployment target
        /// older than the oldest version otherwise supported.
        var isBuildingFor32BitIOS: Bool { get }
    }

    /// Records the results of applying build tool plugins to modules in the package.
    let buildToolPluginResultsByTargetName: [String: [PackagePIFBuilder.BuildToolPluginInvocationResult]]

    /// Whether to create dynamic libraries for dynamic products.
    ///
    /// This tracks removing this *user default* once clients stop relying on this implementation detail:
    /// * <rdar://56889224> Remove IDEPackageSupportCreateDylibsForDynamicProducts.
    let createDylibForDynamicProducts: Bool

    /// When building a static library product for a root package, ensure the final build product is always materialized.
    /// In other words, don't represent it using the `packageProduct` target type which only allows other targets
    /// built from source in the same build to consume it without eagerly linking it into a product.
    let materializeStaticArchiveProductsForRootPackages: Bool

    /// Create dynamic library variants for automatic library products, for use by development-time features such as Previews and Swift Playgrounds.
    let createDynamicVariantsForLibraryProducts: Bool

    /// Controls whether local rpaths are imparted to package consumers and in which configurations.
    public enum AddLocalRpaths: Sendable {
        /// Do not add local rpaths.
        case never
        /// Add rpaths only in the Debug configuration.
        case debugOnly
        /// Add rpaths in both Debug and Release configurations.
        case always
    }

    /// Add rpaths which allow loading libraries adjacent to the current image at runtime. This is desirable
    /// when launching build products from the build directory, but should often be disabled when deploying
    /// the build products to a different location or building the release configuration.
    let addLocalRpaths: AddLocalRpaths

    /// Whether to preserve symbolic links in source file paths instead of resolving them to their
    /// real path.
    let shouldPreserveSymlinks: Bool

    /// Package display version, if any (i.e., it can be a version, branch or a git ref).
    let packageDisplayVersion: String?

    let pkgConfigDirectories: [AbsolutePath]

    /// The warning-control flags the user passed on the command line.
    let warningControlFlags: [String]

    /// The file system to read from.
    let fileSystem: FileSystem

    /// Whether to suppress warnings from compilers, linkers, and other build tools for package dependencies.
    private var suppressWarningsForPackageDependencies: Bool {
        UserDefaults.standard.bool(forKey: "SuppressWarningsForPackageDependencies", defaultValue: true)
    }

    /// Whether to skip running the static analyzer for package dependencies.
    private var skipStaticAnalyzerForPackageDependencies: Bool {
        UserDefaults.standard.bool(forKey: "SkipStaticAnalyzerForPackageDependencies", defaultValue: true)
    }

    public static func computePackageProductFrameworkName(productName: String) -> String {
        "\(productName)_\(String(productName.hash, radix: 16, uppercase: true))_PackageProduct"
    }

    public init(
        modulesGraph: ModulesGraph,
        resolvedPackage: ResolvedPackage,
        packageManifest: PackageModel.Manifest,
        delegate: PackagePIFBuilder.BuildDelegate,
        buildToolPluginResultsByTargetName: [String: [BuildToolPluginInvocationResult]],
        createDylibForDynamicProducts: Bool = false,
        materializeStaticArchiveProductsForRootPackages: Bool = false,
        createDynamicVariantsForLibraryProducts: Bool = true,
        addLocalRpaths: AddLocalRpaths = .always,
        shouldPreserveSymlinks: Bool,
        packageDisplayVersion: String?,
        pkgConfigDirectories: [AbsolutePath],
        warningControlFlags: [String] = [],
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope,
    ) {
        self.package = resolvedPackage
        self.packageManifest = packageManifest
        self.modulesGraph = modulesGraph
        self.delegate = delegate
        self.buildToolPluginResultsByTargetName = buildToolPluginResultsByTargetName
        self.createDylibForDynamicProducts = createDylibForDynamicProducts
        self.materializeStaticArchiveProductsForRootPackages = materializeStaticArchiveProductsForRootPackages
        self.createDynamicVariantsForLibraryProducts = createDynamicVariantsForLibraryProducts
        self.packageDisplayVersion = packageDisplayVersion
        self.pkgConfigDirectories = pkgConfigDirectories
        self.fileSystem = fileSystem
        self.observabilityScope = observabilityScope
        self.addLocalRpaths = addLocalRpaths
        self.warningControlFlags = warningControlFlags
        self.shouldPreserveSymlinks = shouldPreserveSymlinks
    }

    public init(
        modulesGraph: ModulesGraph,
        resolvedPackage: ResolvedPackage,
        packageManifest: PackageModel.Manifest,
        delegate: PackagePIFBuilder.BuildDelegate,
        buildToolPluginResultsByTargetName: [String: BuildToolPluginInvocationResult],
        createDylibForDynamicProducts: Bool = false,
        materializeStaticArchiveProductsForRootPackages: Bool = false,
        createDynamicVariantsForLibraryProducts: Bool = true,
        addLocalRpaths: AddLocalRpaths = .always,
        shouldPreserveSymlinks: Bool = false,
        packageDisplayVersion: String?,
        pkgConfigDirectories: [AbsolutePath],
        warningControlFlags: [String] = [],
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope,
    ) {
        self.package = resolvedPackage
        self.packageManifest = packageManifest
        self.modulesGraph = modulesGraph
        self.delegate = delegate
        self.buildToolPluginResultsByTargetName = buildToolPluginResultsByTargetName.mapValues { [$0] }
        self.createDylibForDynamicProducts = createDylibForDynamicProducts
        self.materializeStaticArchiveProductsForRootPackages = materializeStaticArchiveProductsForRootPackages
        self.createDynamicVariantsForLibraryProducts = createDynamicVariantsForLibraryProducts
        self.addLocalRpaths = addLocalRpaths
        self.packageDisplayVersion = packageDisplayVersion
        self.pkgConfigDirectories = pkgConfigDirectories
        self.warningControlFlags = warningControlFlags
        self.fileSystem = fileSystem
        self.observabilityScope = observabilityScope
        self.shouldPreserveSymlinks = shouldPreserveSymlinks
    }

    /// Build an empty PIF project.
    public func buildEmptyPIF() {
        self._pifProject = PackagePIFBuilder.buildEmptyPIF(package: self.package.underlying)
    }

    /// Build an empty PIF project for the specified `Package`.

    public static func buildEmptyPIF(package: PackageModel.Package) -> ProjectModel.Project {
        self.buildEmptyPIF(
            id: "PACKAGE:\(package.identity)",
            path: package.manifest.path.pathString,
            projectDir: package.path.pathString,
            name: package.name,
            developmentRegion: package.manifest.defaultLocalization
        )
    }

    /// Build an empty PIF project.
    public static func buildEmptyPIF(
        id: String,
        path: String,
        projectDir: String,
        name: String,
        developmentRegion: String? = nil
    ) -> ProjectModel.Project {
        var project = ProjectModel.Project(
            id: GUID(id),
            path: path,
            projectDir: projectDir,
            name: name,
            developmentRegion: developmentRegion
        )
        let settings = ProjectModel.BuildSettings()

        project.addBuildConfig { id in ProjectModel.BuildConfig(id: id, name: "Debug", settings: settings) }
        project.addBuildConfig { id in ProjectModel.BuildConfig(id: id, name: "Release", settings: settings) }

        return project
    }

    /// Build a *placeholder* PIF project.
    public func buildPlaceholderPIF(id: String, path: String, projectDir: String, name: String) -> ModuleOrProduct {
        let (project, placeholderModule) = PackagePIFBuilder.buildPlaceholderPIF(
            id: id,
            path: path,
            projectDir: projectDir,
            name: name,
            targetBuildSettings: self.package.underlying.packageBaseBuildSettings,
            developmentRegion: self.package.manifest.defaultLocalization
        )
        self._pifProject = project
        return placeholderModule
    }

    /// Build a *placeholder* PIF project for the specified `Package`.
    public static func buildPlaceholderPIF(
        package: PackageModel.Package
    ) -> (project: ProjectModel.Project, placeholder: ModuleOrProduct) {
        self.buildPlaceholderPIF(
            id: "PACKAGE:\(package.identity)",
            path: package.manifest.path.pathString,
            projectDir: package.path.pathString,
            name: package.name,
            targetBuildSettings: package.packageBaseBuildSettings,
            developmentRegion: package.manifest.defaultLocalization
        )
    }

    /// Build a *placeholder* PIF project.
    ///
    /// The project contains a single *aggregate* target, `PACKAGE-PLACEHOLDER:<id>`, which has no
    /// product and no build phases, and so builds nothing. Contrast with `buildEmptyPIF`, which
    /// produces a project with no targets at all.
    ///
    /// Requires no builder instance, and so can be used for a package that failed to load.
    public static func buildPlaceholderPIF(
        id: String,
        path: String,
        projectDir: String,
        name: String,
        targetBuildSettings: ProjectModel.BuildSettings,
        developmentRegion: String? = nil
    ) -> (project: ProjectModel.Project, placeholder: ModuleOrProduct) {
        var packageProject = ProjectModel.Project(
            id: GUID(id),
            path: path,
            projectDir: projectDir,
            name: name,
            developmentRegion: developmentRegion
        )

        let projectSettings = ProjectModel.BuildSettings()

        packageProject.addBuildConfig { id in ProjectModel.BuildConfig(id: id, name: "Debug", settings: projectSettings) }
        packageProject.addBuildConfig { id in ProjectModel.BuildConfig(id: id, name: "Release", settings: projectSettings) }

        // A new project can *not* already contain this target, so adding it cannot fail.
        let targetKeyPath = try! packageProject.addAggregateTarget { _ in
            ProjectModel.AggregateTarget(id: "PACKAGE-PLACEHOLDER:\(id)", name: id)
        }

        packageProject[keyPath: targetKeyPath].common.addBuildConfig { id in
            ProjectModel.BuildConfig(id: id, name: "Debug", settings: targetBuildSettings)
        }
        packageProject[keyPath: targetKeyPath].common.addBuildConfig { id in
            ProjectModel.BuildConfig(id: id, name: "Release", settings: targetBuildSettings)
        }

        let placeholderModule = ModuleOrProduct(
            type: .placeholder,
            name: name,
            moduleName: name,
            pifTarget: .aggregate(packageProject[keyPath: targetKeyPath]),
            indexableFileURLs: [],
            headerFiles: [],
            linkedPackageBinaries: [],
            swiftLanguageVersion: nil,
            declaredPlatforms: nil,
            deploymentTargets: nil,
            toolsVersion: nil
        )
        return (packageProject, placeholderModule)
    }

    // FIXME: Maybe break this up in a `ArtifactMetadata` protocol and two value types —— Paulo
    // Like `ProductMetadata` and also `ModuleMetadata`.

    /// Value type with information about a given PIF module or product.
    public struct ModuleOrProduct {
        public var type: ModuleOrProductType
        public var name: String
        public var moduleName: String?
        public var isDynamicLibraryVariant: Bool = false

        public var pifTarget: ProjectModel.BaseTarget?

        public var indexableFileURLs: [SourceControlURL]
        public var headerFiles: Set<AbsolutePath>
        public var buildToolPluginInputs: Set<AbsolutePath>
        public var doccCatalogs: Set<AbsolutePath>
        /// Source files implementing the plugin represented by this target, which
        /// are compiled during build planning as opposed to participating in the
        /// build itself.
        public var pluginScriptSourcePaths: [AbsolutePath]
        public var linkedPackageBinaries: [LinkedPackageBinary]

        public var swiftLanguageVersion: String?

        public var declaredPlatforms: [PackageModel.Platform]?
        public var deploymentTargets: [PackageModel.Platform: String?]?
        public var toolsVersion: ToolsVersion?
    }

    public struct LinkedPackageBinary {
        public let name: String
        public let type: BinaryType
        public let packageIdentity: PackageIdentity

        @frozen
        public enum BinaryType {
            case product
            case target
        }

        public init(product: String, packageIdentity: PackageIdentity) {
            self.name = product
            self.type = .product
            self.packageIdentity = packageIdentity
        }

        public init(module: String, packageIdentity: PackageIdentity) {
            self.name = module
            self.type = .target
            self.packageIdentity = packageIdentity
        }
    }

    public enum ModuleOrProductType: String, Sendable, CustomStringConvertible {
        // Products.
        case application
        case staticArchive
        case commonObject
        case dynamicLibrary
        case framework
        case executable
        case unitTest
        case unitTestRunner
        case bundle
        case resourceBundle
        case packageProduct
        case commandPlugin
        case buildToolPlugin

        // Modules.
        case module
        case plugin
        case macro
        case placeholder

        public var description: String { rawValue }

        init(from pifProductType: ProjectModel.Target.ProductType) {
            self = switch pifProductType {
            case .application: .application
            case .commonStaticArchive: .staticArchive
            case .staticArchive: .staticArchive
            case .commonObject: .commonObject
            case .objectFile: .commonObject
            case .dynamicLibrary: .dynamicLibrary
            case .framework: .framework
            case .executable: .executable
            case .unitTest: .unitTest
            case .swiftpmTestRunner: .unitTestRunner
            case .bundle: .bundle
            case .packageProduct: .packageProduct
            case .hostBuildTool: fatalError("Unexpected hostBuildTool type")
            @unknown default:
                fatalError("Unknown product type: \(pifProductType)")
            }
        }
    }

    /// Build the PIF.
    @discardableResult
    public func build() throws -> [ModuleOrProduct] {
        self.log(
            .debug,
            "Building PIF project for package '\(self.package.identity)' " +
            "(\(package.products.count) products, \(package.modules.count) modules)"
        )

        var projectBuilder = PackagePIFProjectBuilder(createForPackage: package, builder: self)
        self.addProjectBuildSettings(&projectBuilder)

        //
        // Construct PIF *targets* (for modules, products, and test bundles) based on the contents
        // of the parsed package. These PIF targets will be sent down to Swift Build.
        //
        // We also track all constructed objects as `ModuleOrProduct` value for easy introspection by clients.
        // In SwiftPM a product is a codeless entity with a reference to the modules(s) that contains the
        // implementation. In order to avoid creating two ModuleOrProducts for each product in the package,
        // the logic below creates a single unified ModuleOrProduct from the combination of a product
        // and the single target that contains its implementation.
        //
        // Products. SwiftPM considers unit tests to be products, so in this discussion, the term *product*
        // refers to an *executable*, a *library*, or an *unit test*.
        //
        // Automatic libraries. The current implementation treats all automatic libraries as *static*;
        // in the future, we will want to do more holistic analysis so that the decision about whether
        // or not to build a separate dynamic library for a package library product takes into account
        // the structure of the client(s).
        //

        self.log(.debug, "Processing \(package.products.count) products:")

        // For each of the **products** in the package we create a corresponding `PIFTarget` of the appropriate type.
        for product in self.package.products {
            switch product.type {
            case .library(.static):
                let libraryType = self.delegate.customLibraryType(product: product.underlying) ?? .static
                try projectBuilder.makeLibraryProduct(product, type: libraryType)

            case .library(.dynamic):
                let libraryType = self.delegate.customLibraryType(product: product.underlying) ?? .dynamic
                try projectBuilder.makeLibraryProduct(product, type: libraryType)

            case .library(.automatic):
                // Check if this is a system library product.
                if product.isSystemLibraryProduct {
                    try projectBuilder.makeSystemLibraryProduct(product)
                } else {
                    // Otherwise, it is a regular library product.
                    let libraryType = self.delegate.customLibraryType(product: product.underlying) ?? .automatic
                    try projectBuilder.makeLibraryProduct(product, type: libraryType)
                }

            case .executable, .test, .snippet:
                if product.type == .test, let mainTarget = product.mainModule,
                   mainTarget.isTestSupportModule {
                    // Skip creating a test bundle product as this is a shared test helper library.
                    // It will be built as a static library in the modules loop below.
                    break
                }
                try projectBuilder.makeMainModuleProduct(product)

            case .plugin:
                try projectBuilder.makePluginProduct(product)

            case .macro:
                break // TODO: Double-check what's going on here as we skip snippet modules too (rdar://147705448)
            }
        }

        self.log(.debug, "Processing \(package.modules.count) modules:")

        // For each of the **modules** in the package other than those that are the *main* module of a product
        // —— which we've already dealt with above —— we create a corresponding `PIFTarget` of the appropriate type.
        for module in self.package.modules {
            switch module.type {
            case .executable:
                try projectBuilder.makeTestableExecutableSourceModule(module)

            case .snippet:
                // Already handled as a product. Note that snippets don't need testable modules.
                break

            case .library:
                try projectBuilder.makeLibraryModule(module)

            case .systemModule:
                try projectBuilder.makeSystemLibraryModule(module)

            case .test:
                if module.isTestSupportModule {
                    self.log(.debug, "Building test module '\(module.name)' as a static library as it is depended on by other test target(s)")
                    try projectBuilder.makeTestSupportModule(module)
                }

            case .binary:
                // Skip binary module targets.
                break

            case .plugin:
                try projectBuilder.makePluginModule(module)

            case .macro:
                try projectBuilder.makeMacroModule(module)

            case .prebuilt:
                try projectBuilder.makePrebuiltTarget(module)
            }
        }

        let customModulesAndProducts = try delegate.addCustomTargets(pifProject: &projectBuilder.project)
        projectBuilder.builtModulesAndProducts.append(contentsOf: customModulesAndProducts)

        try projectBuilder.makePackageTestProduct()

        self._pifProject = projectBuilder.project
        return projectBuilder.builtModulesAndProducts
    }

    /// Configure the project-wide build settings.
    /// First we set those that are in common between the "Debug" and "Release" configurations, and then we set those
    /// that are different.
    private func addProjectBuildSettings(_ builder: inout PackagePIFProjectBuilder) {
        var settings = ProjectModel.BuildSettings()
        settings[.PRODUCT_NAME] = "$(TARGET_NAME)"
        settings[.SUPPORTED_PLATFORMS] = ["$(AVAILABLE_PLATFORMS)"]
        settings[.SKIP_INSTALL] = "YES"
        settings[.MACOSX_DEPLOYMENT_TARGET] = builder.deploymentTargets[.macOS] ?? nil
        settings[.IPHONEOS_DEPLOYMENT_TARGET] = builder.deploymentTargets[.iOS] ?? nil
        if let deploymentTarget_macCatalyst = builder.deploymentTargets[.macCatalyst] ?? nil {
            settings[.IPHONEOS_DEPLOYMENT_TARGET, .macCatalyst] = deploymentTarget_macCatalyst
        }
        settings[.TVOS_DEPLOYMENT_TARGET] = builder.deploymentTargets[.tvOS] ?? nil
        settings[.WATCHOS_DEPLOYMENT_TARGET] = builder.deploymentTargets[.watchOS] ?? nil
        settings[.DRIVERKIT_DEPLOYMENT_TARGET] = builder.deploymentTargets[.driverKit] ?? nil
        settings[.XROS_DEPLOYMENT_TARGET] = builder.deploymentTargets[.visionOS] ?? nil

        for machoPlatform: ProjectModel.BuildSettings.Platform in [ProjectModel.BuildSettings.Platform.macOS, .macCatalyst, .iOS, .watchOS, .tvOS, .xrOS, .driverKit] {
            settings[.DYLIB_INSTALL_NAME_BASE, machoPlatform] = "@rpath"
            settings[.CLANG_ENABLE_MODULES, machoPlatform] = "YES"
        }

        settings[.USE_HEADERMAP] = "NO"
        settings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) { $0.append("-DXcode") }

        // TODO: Might be relevant to make customizable —— Paulo
        // (If we want to be extra careful with differences to the existing PIF in the SwiftPM.)
        settings[.OTHER_CFLAGS] = ["$(inherited)", "-DXcode"]

        if !self.delegate.isRootPackage {
            settings[.BUILD_SERVER_PROTOCOL_TARGET_TAGS, default: ["$(inherited)"]].append("dependency")
        }

        if self.delegate.isRemote {
            if self.suppressWarningsForPackageDependencies {
                settings[.SUPPRESS_WARNINGS] = "YES"
            }
            if self.skipStaticAnalyzerForPackageDependencies {
                settings[.SKIP_CLANG_STATIC_ANALYZER] = "YES"
            }
        } else if !self.warningControlFlags.isEmpty {
            settings[.OTHER_SWIFT_FLAGS].lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) {
                $0.append(contentsOf: self.warningControlFlags)
            }
        }

        settings[.SWIFT_ACTIVE_COMPILATION_CONDITIONS]
            .lazilyInitializeAndMutate(initialValue: ["$(inherited)"]) { $0.append("SWIFT_PACKAGE") }
        settings[.GCC_PREPROCESSOR_DEFINITIONS] = ["$(inherited)", "SWIFT_PACKAGE"]
        settings[.KEEP_PRIVATE_EXTERNS] = "NO"

        // We currently deliberately do not support Swift ObjC interface headers.
        settings[.SWIFT_INSTALL_OBJC_HEADER] = "NO"
        settings[.SWIFT_OBJC_INTERFACE_HEADER_NAME] = ""

        // rdar://47937899 (Don't try to link frameworks to object files)
        //  - looks like this defaults to OTHER_LDFLAGS (via xcspec) which can result in linking frameworks to mh_objects which is unwanted.
        settings[.OTHER_LDRFLAGS] = []

        // Packages use the SwiftPM workspace's cache directory as a compiler working directory to maximize module
        // sharing.
        settings[.COMPILER_WORKING_DIRECTORY] = "$(WORKSPACE_DIR)"

        // Defer to the build system for linker driver selection.
        settings[.LINKER_DRIVER] = "auto"

        // Don't emit warnings when a target exports no symbols (e.g. the empty library template)
        settings[.LIBTOOL_NO_WARNING_FOR_NO_SYMBOLS] = "YES"

        // Hook to customize the project-wide build settings.
        self.delegate.configureProjectBuildSettings(&settings)

        for (platform, platformOptions) in self.package.sdkOptions(delegate: self.delegate) {
            guard let pifPlatform = try? ProjectModel.BuildSettings.Platform(from: platform) else {
                log(.warning, "Ignoring options '\(platformOptions.joined(separator: " "))' specified for unknown platform \(platform.name)")
                continue
            }
            settings[.SPECIALIZATION_SDK_OPTIONS, pifPlatform] = (settings[.SPECIALIZATION_SDK_OPTIONS, pifPlatform] ?? []) + platformOptions
        }

        let deviceFamilyIDs: Set<Int> = self.delegate.deviceFamilyIDs()
        settings[.TARGETED_DEVICE_FAMILY] = deviceFamilyIDs.sorted().map { String($0) }.joined(separator: ",")

        // This will add the XCTest related search paths automatically,
        // including the Swift overlays.
        settings[.ENABLE_TESTING_SEARCH_PATHS] = "YES"

        // Disable signing for all the things since there is no way
        // to configure signing information in packages right now.
        settings[.ENTITLEMENTS_REQUIRED] = "NO"
        settings[.CODE_SIGNING_REQUIRED] = "NO"
        settings[.CODE_SIGN_IDENTITY] = ""

        // If in a workspace that's set to build packages for _arm64e_, pass that along to Swift Build.
        let arm64ePlatforms: [PackageModel.Platform] = [.iOS, .macOS, .visionOS]
        for arm64ePlatform in arm64ePlatforms {
            if self.delegate.shouldPackagesBuildForARM64e(platform: arm64ePlatform) {
                let pifPlatform: ProjectModel.BuildSettings.Platform
                do {
                    pifPlatform = try .init(from: arm64ePlatform)
                } catch {
                    preconditionFailure("Unhandled arm64e platform: \(error)")
                }
                settings[.ARCHS, pifPlatform] = (settings[.ARCHS, pifPlatform] ?? []) + ["arm64e"]
            }
        }

        // Add the build settings that are specific to debug builds, and set those as the "Debug" configuration.
        var debugSettings = settings
        debugSettings[.COPY_PHASE_STRIP] = "NO"
        //TODO would be nice to have this defaulted by the build systems as we may want different default based on platform (ie codeview for windows)
        debugSettings[.DEBUG_INFORMATION_FORMAT] = "dwarf"
        debugSettings[.ENABLE_NS_ASSERTIONS] = "YES"
        debugSettings[.GCC_OPTIMIZATION_LEVEL] = "0"
        debugSettings[.ONLY_ACTIVE_ARCH] = "YES"
        debugSettings[.SWIFT_OPTIMIZATION_LEVEL] = "-Onone"
        debugSettings[.ENABLE_TESTABILITY] = "YES"
        debugSettings[.SWIFT_ACTIVE_COMPILATION_CONDITIONS, default: []].append(contentsOf: ["DEBUG"])
        debugSettings[.GCC_PREPROCESSOR_DEFINITIONS, default: ["$(inherited)"]].append(contentsOf: ["DEBUG=1"])
        debugSettings[.INDEX_ENABLE_DATA_STORE] = "YES"
        builder.project.addBuildConfig { id in BuildConfig(id: id, name: "Debug", settings: debugSettings) }

        // Add the build settings that are specific to release builds, and set those as the "Release" configuration.
        var releaseSettings = settings
        releaseSettings[.COPY_PHASE_STRIP] = "YES"
        //TODO would be nice to have this defaulted by the build systems as we may want different default based on platform (ie codeview for windows)
        releaseSettings[.DEBUG_INFORMATION_FORMAT] = "dwarf-with-dsym"
        releaseSettings[.GCC_OPTIMIZATION_LEVEL] = "s"
        releaseSettings[.SWIFT_OPTIMIZATION_LEVEL] = "-Owholemodule"
        releaseSettings[.DEPLOYMENT_POSTPROCESSING] = "YES"
        builder.project.addBuildConfig { id in BuildConfig(id: id, name: "Release", settings: releaseSettings) }
    }

    private enum SourceModuleType {
        case dynamicLibrary
        case staticLibrary
        case executable
        case macro
    }

    struct EmbedResourcesResult {
        let bundleName: String?
        let shouldGenerateBundleAccessor: Bool
        let shouldGenerateEmbedInCodeAccessor: Bool
    }

    struct Resource {
        let path: String
        let rule: PackageModel.Resource.Rule

        init(path: String, rule: PackageModel.Resource.Rule) {
            self.path = path
            self.rule = rule
        }

        init(_ resource: PackageModel.Resource) {
            self.path = resource.path.pathString
            self.rule = resource.rule
        }
    }
}

// MARK: - Helpers

extension PackagePIFBuilder.ModuleOrProduct {
    public init(
        type moduleOrProductType: PackagePIFBuilder.ModuleOrProductType,
        name: String,
        moduleName: String?,
        pifTarget: ProjectModel.BaseTarget?,
        indexableFileURLs: [SourceControlURL] = [],
        headerFiles: Set<AbsolutePath> = [],
        buildToolPluginInputs: Set<AbsolutePath> = [],
        doccCatalogs: Set<AbsolutePath> = [],
        pluginScriptSourcePaths: [AbsolutePath] = [],
        linkedPackageBinaries: [PackagePIFBuilder.LinkedPackageBinary] = [],
        swiftLanguageVersion: String? = nil,
        declaredPlatforms: [PackageModel.Platform]? = [],
        deploymentTargets: [PackageModel.Platform: String?]? = [:],
        toolsVersion: ToolsVersion?
    ) {
        self.type = moduleOrProductType
        self.name = name
        self.moduleName = moduleName
        self.pifTarget = pifTarget
        self.indexableFileURLs = indexableFileURLs
        self.pluginScriptSourcePaths = pluginScriptSourcePaths
        self.headerFiles = headerFiles
        self.buildToolPluginInputs = buildToolPluginInputs
        self.doccCatalogs = doccCatalogs
        self.linkedPackageBinaries = linkedPackageBinaries
        self.swiftLanguageVersion = swiftLanguageVersion
        self.declaredPlatforms = declaredPlatforms
        self.deploymentTargets = deploymentTargets
        self.toolsVersion = toolsVersion
    }
}

enum PIFBuildingError: Error {
    case packageExtensionFeatureNotEnabled
}

extension PackagePIFBuilder.LinkedPackageBinary {
    init?(module: ResolvedModule) {
        switch module.type {
        case .executable, .snippet, .test:
            self.init(product: module.name, packageIdentity: module.packageIdentity)

        case .library, .binary, .macro:
            self.init(module: module.name, packageIdentity: module.packageIdentity)

        case .systemModule, .plugin, .prebuilt:
            return nil
        }
    }

    init?(dependency: ResolvedModule.Dependency) {
        switch dependency {
        case .product(let productDependency, _):
            guard productDependency.hasSourceTargets else { return nil }
            self.init(product: productDependency.name, packageIdentity: productDependency.packageIdentity)

        case .module(let moduleDependency, _):
            self.init(module: moduleDependency)
        }
    }
}

extension PackagePIFBuilder.BuildDelegate {
    public var isBuildingFor32BitIOS: Bool { false }
}
