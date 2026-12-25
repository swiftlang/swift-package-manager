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

import protocol TSCBasic.FileSystem
import struct TSCUtility.Version

public import struct Basics.AbsolutePath
public import struct Basics.Diagnostic
public import struct Basics.ObservabilityMetadata
public import struct Basics.RelativePath
public import struct Basics.SourceControlURL
public import class Basics.ObservabilityScope
public import class Basics.ObservabilitySystem
public import class Basics.ThreadSafeArrayStore

import enum PackageModel.BuildConfiguration
import enum PackageModel.BuildSettings
import struct PackageModel.ClangModuleInfo
import class PackageModel.ClangModule
import struct PackageModel.ConfigurationCondition
import class PackageModel.Manifest
import class PackageModel.Module
import enum PackageModel.ModuleMapType
import class PackageModel.Package
import enum PackageModel.PackageCondition
import struct PackageModel.PackageIdentity
import struct PackageModel.Platform
import struct PackageModel.PlatformDescription
import struct PackageModel.PlatformRegistry
import struct PackageModel.PlatformsCondition
import struct PackageModel.PlatformVersion
import class PackageModel.PluginModule
import class PackageModel.PrebuiltTarget
import class PackageModel.Product
import enum PackageModel.ProductType
import struct PackageModel.Resource
import struct PackageModel.SupportedPlatform
import struct PackageModel.SwiftLanguageVersion
import class PackageModel.SwiftModule
import class PackageModel.SystemLibraryModule
import struct PackageModel.ToolsVersion
import struct PackageModel.TraitCondition

public import struct PackageGraph.ResolvedModule
public import struct PackageGraph.ResolvedPackage
public import struct PackageGraph.ResolvedProduct

import func PackageLoading.pkgConfigArgs

import SPMBuildCore

public import enum SwiftBuild.ProjectModel

// MARK: - PIF GUID Helpers

public enum TargetSuffix: String, CaseIterable {
    case testable, dynamic

    func hasSuffix(id: GUID) -> Bool {
        id.value.hasSuffix("-\(self.rawValue)")
    }
}

extension TargetSuffix? {
    func uniqueDescription(forName name: String) -> String {
        switch self {
        case .some(let suffix):
            "-\(String(name.hash, radix: 16, uppercase: true))-\(suffix.rawValue)"
        case .none:
            ""
        }
    }
}

extension GUID {
    func hasSuffix(_ suffix: TargetSuffix) -> Bool {
        self.value.hasSuffix("-\(suffix.rawValue)")
    }
}

extension PackageModel.Module {
    var pifTargetGUID: GUID { pifTargetGUID(suffix: nil) }

    func pifTargetGUID(suffix: TargetSuffix?) -> GUID {
        PackagePIFBuilder.targetGUID(forModuleName: self.name, suffix: suffix)
    }

    var doccCatalogPaths: Set<AbsolutePath> {
        var result: Set<AbsolutePath> = []
        for path in self.resources.map(\.path) + self.ignored + self.others {
            if path.extension == "docc" {
                result.insert(path)
            }
        }
        return result
    }
}

extension PackageGraph.ResolvedModule {
    var pifTargetGUID: GUID { pifTargetGUID(suffix: nil) }

    func pifTargetGUID(suffix: TargetSuffix?) -> GUID {
        self.underlying.pifTargetGUID(suffix: suffix)
    }
}

extension PackageModel.Product {
    var pifTargetGUID: GUID { pifTargetGUID(suffix: nil) }

    func pifTargetGUID(suffix: TargetSuffix?) -> GUID {
        PackagePIFBuilder.targetGUID(forProductName: self.name, withId:self.identity, suffix: suffix)
    }
}

extension PackageGraph.ResolvedProduct {
    var pifTargetGUID: GUID { pifTargetGUID(suffix: nil) }

    func pifTargetGUID(suffix: TargetSuffix?) -> GUID {
        self.underlying.pifTargetGUID(suffix: suffix)
    }

    func targetName(suffix: TargetSuffix? = nil) -> String {
        PackagePIFBuilder.targetName(forProductName: self.name, suffix: suffix)
    }
}

extension PackagePIFBuilder {
    /// Helper function to consistently generate a PIF target identifier string for a module in a package.
    ///
    /// This format helps make sure that there is no collision with any other PIF targets,
    /// and in particular that a PIF target and a PIF product can have the same name (as they often do).
    static func targetGUID(forModuleName name: String, suffix: TargetSuffix? = nil) -> GUID {
        let suffixDescription = suffix.uniqueDescription(forName: name)
        return "PACKAGE-TARGET:\(name)\(suffixDescription)"
    }

    /// Helper function to consistently generate a PIF target identifier string for a product in a package.
    ///
    /// This format helps make sure that there is no collision with any other PIF targets,
    /// and in particular that a PIF target and a PIF product can have the same name (as they often do).
    public static func targetGUID(forProductName name: String, withId id: String, suffix: TargetSuffix? = nil) -> GUID {
        let suffixDescription: String = suffix.uniqueDescription(forName: name)
        return "PACKAGE-PRODUCT:\(id).\(name)\(suffixDescription)"
    }

    /// Helper function to consistently generate a target name string for a product in a package.
    ///
    /// This format helps make sure that modules and products with the same name (as they often have)
    /// have different target names in the PIF.
    public static func targetName(forProductName name: String, suffix: TargetSuffix? = nil) -> String {
        let suffix = suffix?.rawValue ?? ""
        return "\(name)\(suffix)-product"
    }

    /// Helper function to consistently generate a target name string for a module in a product.
    package static func targetName(forModuleName name: String, suffix: TargetSuffix? = nil) -> String {
        let suffix = suffix?.rawValue ?? ""
        return "\(name)\(suffix)"
    }
    
    /// Removes known TargetSuffix patterns from a name string.
    private static func removeSuffix(from name: String) -> String {
        for suffix in TargetSuffix.allCases {
            let suffixPattern: String
            switch suffix {
            case .testable, .dynamic:
                suffixPattern = "-\(suffix.rawValue)"
                if name.hasSuffix(suffixPattern) {
                    return String(name.dropLast(suffixPattern.count))
                }
            }
        }
        return name
    }

    /// Extracts a Swift Package product name from a PIF target name.
    ///
    /// This reverses the conversion performed by `targetName(forProductName:suffix:)`.
    /// Returns `nil` if the target name doesn't represent a product (i.e., doesn't end with "-product").
    ///
    /// - Parameter targetName: The PIF target name to parse
    /// - Returns: The Swift Package product name, or `nil` if this isn't a product target name
    package static func productName(forTargetName targetName: String) -> String? {
        guard targetName.hasSuffix("-product") else {
            return nil
        }
        let nameWithoutProduct = String(targetName.dropLast("-product".count))
        return removeSuffix(from: nameWithoutProduct)
    }

        /// Extracts a Swift Package module name from a PIF target name.
    ///
    /// This reverses the conversion performed by `targetName(forModuleName:suffix:)`.
    /// Returns `nil` if the target name represents a product or resource bundle.
    ///
    /// - Parameter targetName: The PIF target name to parse
    /// - Returns: The Swift Package module name, or `nil` if this isn't a module target name
    ///
    /// - Note: Resource bundle target names follow the pattern `packageName_moduleName`
    ///   (e.g., `swift-nio_NIOPosix`, `swift-crypto__CryptoExtras`) and are excluded.
    ///   However, module names can start with `_` (e.g., `_CryptoExtras`, `__AsyncFileSystem`).
    package static func moduleName(forTargetName targetName: String) -> String? {
        guard !targetName.hasSuffix("-product") else {
            return nil
        }
        // Resource bundle target names follow the pattern packageName_moduleName
        // e.g., swift-nio_NIOPosix, swift-crypto__CryptoExtras
        // So should be ignored by moduleName()
        // But moduleName can start with _, like _CryptoExtras and __AsyncFileSystem
        if targetName.contains("_") && targetName.first != "_" {
            return nil
        }
        return removeSuffix(from: targetName)
    }
}

// MARK: - SwiftPM PackageModel Helpers

extension PackageModel.PackageIdentity {
    var c99name: String {
        self.description.spm_mangledToC99ExtendedIdentifier()
    }
}

extension PackageModel.Package {
    /// Package name as defined in the manifest.
    var name: String {
        self.manifest.displayName
    }

    var packageBaseBuildSettings: ProjectModel.BuildSettings {
        var settings = BuildSettings()
        settings[.SDKROOT] = "auto"
        settings[.SDK_VARIANT] = "auto"

        if self.manifest.toolsVersion >= ToolsVersion.v6_0 {
            if let version = manifest.version, !version.isPrerelease && !version.hasBuildMetadata {
                settings[.SWIFT_USER_MODULE_VERSION] = version.stringRepresentation
            }
        }
        return settings
    }
}

extension PackageModel.Module {
    var isExecutable: Bool {
        switch self.type {
        case .executable, .snippet:
            true
        case .library, .test, .macro, .systemModule, .plugin, .binary, .prebuilt:
            false
        }
    }

    var isBinary: Bool {
        switch self.type {
        case .binary:
            true
        case .library, .executable, .snippet, .test, .plugin, .macro, .systemModule, .prebuilt:
            false
        }
    }

    /// Is this a source module? i.e., one that's compiled into a module from source code.
    var isSourceModule: Bool {
        switch self.type {
        case .library, .executable, .snippet, .test, .macro:
            true
        case .systemModule, .plugin, .binary, .prebuilt:
            false
        }
    }
}

extension PackageModel.ProductType {
    var targetType: Module.Kind {
        switch self {
        case .executable: .executable
        case .snippet: .snippet
        case .test: .test
        case .library: .library
        case .plugin: .plugin
        case .macro: .macro
        }
    }
}

extension PackageModel.Platform {
    static var knownPlatforms: Set<PackageModel.Platform> {
        Set(PlatformRegistry.default.knownPlatforms)
    }
}

extension Sequence<PackageModel.PackageCondition> {
    func toPlatformFilter(toolsVersion: ToolsVersion) -> Set<ProjectModel.PlatformFilter> {
        return .init(self.flatMap { packageCondition -> [ProjectModel.PlatformFilter] in
            if let prebuiltsCondition = packageCondition.prebuiltsCondition,
               let host = Platform.prebuiltsHost,
               let hostPlatform = try? ProjectModel.BuildSettings.Platform(from: host)
            {
                return hostPlatform.toPlatformFilter().map {
                    var filter = $0
                    // Exclude the host platform if not whenHost.
                    filter.exclude = !prebuiltsCondition.whenHost
                    return filter
                }
            }

            guard let platforms = packageCondition.platformsCondition?.platforms else {
                return []
            }

            var pifPlatformsForCondition: [ProjectModel.BuildSettings.Platform] = platforms
                .compactMap { try? ProjectModel.BuildSettings.Platform(from: $0) }

            // Treat catalyst like macOS for backwards compatibility with older tools versions.
            if pifPlatformsForCondition.contains(.macOS), toolsVersion < ToolsVersion.v5_5 {
                pifPlatformsForCondition.append(.macCatalyst)
            }
            return pifPlatformsForCondition.flatMap { $0.toPlatformFilter() }
        })
    }

    var splitIntoConcreteConditions: (
        [PackageModel.Platform?],
        [PackageModel.BuildConfiguration]
    ) {
        var platformConditions: [PackageModel.PlatformsCondition] = []
        var configurationConditions: [PackageModel.ConfigurationCondition] = []

        for packageCondition in self {
            switch packageCondition {
            case .platforms(let condition): platformConditions.append(condition)
            case .configuration(let condition): configurationConditions.append(condition)
            case .traits, .prebuilts:
                // These are resolved in the package graph
                break
            }
        }

        // Determine the *platform* conditions, if any.
        // An empty set means that there are no platform restrictions.
        let platforms: [PackageModel.Platform?] = if platformConditions.isEmpty {
            [nil]
        } else {
            platformConditions.flatMap(\.platforms)
        }

        // Determine the *configuration* conditions, if any.
        // If there are none, we apply the setting to both debug and release builds (ie, `allCases`).
        let configurations: [BuildConfiguration] = if configurationConditions.isEmpty {
            BuildConfiguration.allCases
        } else {
            configurationConditions.map(\.configuration)
        }

        return (platforms, configurations)
    }
}

extension PackageModel.BuildSettings.Declaration {
    var allowsMultipleValues: Bool {
        switch self {
        // Swift.
        case .SWIFT_ACTIVE_COMPILATION_CONDITIONS, .OTHER_SWIFT_FLAGS, .SWIFT_INCLUDE_PATHS:
            true

        case .SWIFT_VERSION:
            false

        case .SWIFT_OBJC_BRIDGING_HEADER, .SWIFT_BRIDGING_HEADER_IS_INTERNAL:
            false

        // C family.
        case .GCC_PREPROCESSOR_DEFINITIONS, .HEADER_SEARCH_PATHS, .OTHER_CFLAGS, .OTHER_CPLUSPLUSFLAGS:
            true

        // Linker.
        case .OTHER_LDFLAGS, .LINK_LIBRARIES, .LINK_FRAMEWORKS:
            true

        default:
            true
        }
    }
}

// MARK: - SwiftPM PackageGraph Helpers

extension PackageGraph.ResolvedPackage {
    var name: String {
        self.underlying.name
    }

    /// The options declared per platform.
    func sdkOptions(delegate: PackagePIFBuilder.BuildDelegate) -> [PackageModel.Platform: [String]] {
        let platformDescriptionsByName: [String: PlatformDescription] = Dictionary(
            uniqueKeysWithValues: self.manifest.platforms.map { platformDescription in
                let key = platformDescription.platformName.lowercased()
                let value = platformDescription
                return (key, value)
            }
        )

        var sdkOptions: [PackageModel.Platform: [String]] = [:]
        for platform in Platform.knownPlatforms {
            sdkOptions[platform] = platformDescriptionsByName[platform.name.lowercased()]?.options

            let customSDKOptions = delegate.customSDKOptions(forPlatform: platform)
            if customSDKOptions.hasContent {
                sdkOptions[platform, default: []].append(contentsOf: customSDKOptions)
            }
        }
        return sdkOptions
    }
}

extension PackageGraph.ResolvedPackage {
    public var packageBaseBuildSettings: ProjectModel.BuildSettings {
        self.underlying.packageBaseBuildSettings
    }
}

extension PackageGraph.ResolvedModule {
    var isExecutable: Bool { self.underlying.isExecutable }
    var isBinary: Bool { self.underlying.isBinary }
    var isSourceModule: Bool { self.underlying.isSourceModule }

    /// The path of the module.
    var path: AbsolutePath { self.underlying.path }

    /// The stable sorted list of resources in the module
    var resources: [PackageModel.Resource] {
        self.underlying.resources.sorted(on: \.path)
    }

    /// The name of the group this module belongs to; by default, the package identity.
    var packageName: String? {
        self.packageAccess ? packageIdentity.c99name : nil
    }

    /// Minimum deployment targets for particular platforms, as declared in the manifest.
    func deploymentTargets(using delegate: PackagePIFBuilder.BuildDelegate) -> [PackageModel.Platform: String] {
        let isUsingXCTest = (self.type == .test)
        let derivedSupportedPlatforms: [SupportedPlatform] = Platform.knownPlatforms.map {
            self.getSupportedPlatform(for: $0, usingXCTest: isUsingXCTest)
        }

        var deploymentTargets: [PackageModel.Platform: String] = [:]
        for derivedSupportedPlatform in derivedSupportedPlatforms {
            deploymentTargets[derivedSupportedPlatform.platform] = derivedSupportedPlatform.version.versionString

            // If the version for this platform wasn't actually declared explicitly in the manifest,
            // try to derive an aligned version from the iOS declaration, if there was one.
            let targetPlatform = derivedSupportedPlatform.platform
            let isPlatformMissing = !self.supportedPlatforms.map(\.platform).contains(targetPlatform)
            guard isPlatformMissing else { continue }

            let iOSDeploymentTarget = self.getSupportedPlatform(for: .iOS, usingXCTest: isUsingXCTest).version
            let mappedVersion = delegate.suggestAlignedPlatformVersionGiveniOSVersion(
                platform: targetPlatform,
                iOSVersion: iOSDeploymentTarget
            )

            if let mappedVersion, PlatformVersion(mappedVersion) >= targetPlatform.oldestSupportedVersion {
                deploymentTargets[targetPlatform] = mappedVersion
            }
        }
        return deploymentTargets
    }

    /// Platforms explicitly declared in the manifest for the purpose of customizing deployment targets.
    ///
    /// This does not include any custom platforms the user may have defined.
    /// A package is still considered to be runnable for *all* platforms.
    var declaredPlatforms: [PackageModel.Platform] {
        let knownPlatforms = Platform.knownPlatforms

        let declaredPlatforms: [PackageModel.Platform] = self.supportedPlatforms.compactMap {
            guard knownPlatforms.contains($0.platform) else { return nil }
            return $0.platform
        }
        return declaredPlatforms
    }

    /// Relative paths of each of the source files (relative to `target.sources.root`).
    var sourceFileRelativePaths: [RelativePath] {
        self.sources.relativePaths.map { try! RelativePath(validating: $0.pathString) }
    }

    /// Absolute path of the top-level directory of the sources.
    var sourceDirAbsolutePath: AbsolutePath {
        try! AbsolutePath(validating: self.sources.root.pathString)
    }

    private var clangModuleInfo: ClangModuleInfo? {
        if let clangModule = self.underlying as? ClangModule {
            return clangModule.clangModuleInfo
        }
        return (self.underlying as? SwiftModule)?.clangModuleInfo
    }

    /// Absolute paths to each of the header files.
    var headerFileAbsolutePaths: [AbsolutePath] {
        self.clangModuleInfo?.headers ?? []
    }

    /// Relative path of the `include` directory (applies to C-language and mixed-language modules).
    var includeDirRelativePath: RelativePath? {
        guard let includeDir = self.clangModuleInfo?.includeDir else { return nil }
        let relativePath = includeDir.relative(to: self.sources.root).pathString
        return try! RelativePath(validating: relativePath)
    }

    /// Include directory as an *absolute* path.
    var includeDirAbsolutePath: AbsolutePath? {
        guard let includeDirRelativePath = self.includeDirRelativePath else { return nil }
        return self.sourceDirAbsolutePath.appending(includeDirRelativePath)
    }

    /// Module map type.
    var moduleMapType: ModuleMapType? {
        self.clangModuleInfo?.moduleMapType
    }

    /// The C language standard for which the module is configured.
    var cLanguageStandard: String? {
        self.clangModuleInfo?.cLanguageStandard
    }

    /// The C++ language standard for which the module is configured.
    var cxxLanguageStandard: String? {
        self.clangModuleInfo?.cxxLanguageStandard
    }

    /// Whether or not this module contains C++ sources.
    var isCxx: Bool {
        if let clangModule = self.underlying as? ClangModule {
            return clangModule.isCXX
        }
        if let swiftModule = self.underlying as? SwiftModule {
            return swiftModule.containsCXX
        }
        return false
    }

    /// The list of swift versions declared by the manifest.
    var declaredSwiftVersions: [SwiftLanguageVersion]? {
        guard let swiftTarget = self.underlying as? SwiftModule else { return nil }
        return swiftTarget.declaredSwiftVersions
    }

    /// Is this a Swift module?
    var usesSwift: Bool {
        self.declaredSwiftVersions != nil
    }

    /// Whether this module mixes Swift and C-family sources.
    var isMixedLanguageModule: Bool {
        (self.underlying as? SwiftModule)?.isMixedLanguage ?? false
    }

    /// Swift language version for which the module is configured.
    func packageSwiftLanguageVersion(manifest: PackageModel.Manifest) -> String? {
        guard let declaredSwiftVersions else { return nil }

        // Probably wrong at this point since we have *per* target versioning,
        // but at the time the original code was written, the version aligned everywhere.
        // See: rdar://147618136 (SwiftPM PIFBuilder — review how we compute the Swift version for a given target).
        let packageSwiftLanguageVersion = declaredSwiftVersions.first ?? manifest.toolsVersion.swiftLanguageVersion
        return packageSwiftLanguageVersion.rawValue
    }

    var pluginsAppliedToModule: [PackageGraph.ResolvedModule] {
        var pluginModules: [PackageGraph.ResolvedModule] = []

        for dependency in self.dependencies {
            switch dependency {
            case .module(let moduleDependency, _):
                if moduleDependency.type == .plugin {
                    pluginModules.append(moduleDependency)
                }
            case .product(let productDependency, _):
                let productPlugins = productDependency.modules.filter { $0.type == .plugin }
                pluginModules.append(contentsOf: productPlugins)
            }
        }
        return pluginModules
    }

    func productRepresentingDependencyOfBuildPlugin(in mainModuleProducts: [ResolvedProduct]) -> ResolvedProduct? {
        // When a dependency package has an explicit product with a different name than the
        // executable target (e.g. product "PluginExecutable2" wrapping target "PluginExecutable"),
        // SwiftPM also auto-promotes an implicit product with the target's name for plugin use.
        // Both match the predicate below, causing `only` to return nil. Prefer explicit products
        // to resolve this ambiguity correctly.
        func matchesDependency(_ mainModuleProduct: ResolvedProduct) -> Bool {
            // Handle binary-only executable products that don't have a main module, i.e. binaryTarget
            guard let mainModule = mainModuleProduct.mainModule else {
                return mainModuleProduct.type == .executable &&
                    mainModuleProduct.modules.only?.type == .binary &&
                    mainModuleProduct.modules.only?.name == self.name
            }
            // NOTE: We can't use the 'id' here as we need to explicitly ignore the build triple because our build
            // triple will be '.tools' while the target we want to depend on will have a build triple of '.destination'.
            // See for more details:
            // https://github.com/swiftlang/swift-package-manager/commit/b22168ec41061ddfa3438f314a08ac7a776bef7a.
            return mainModule.packageIdentity == self.packageIdentity &&
                mainModule.name == self.name
            // Intentionally ignore the build triple!
        }

        let explicitMatch = mainModuleProducts
            .filter { !$0.underlying.isImplicit }
            .only(where: matchesDependency)
        if let explicitMatch {
            return explicitMatch
        }
        return mainModuleProducts.only(where: matchesDependency)
    }

    struct AllBuildSettings {
        typealias SingleValueSettingsByPlatform =
            [ProjectModel.BuildSettings.Platform?: [ProjectModel.BuildSettings.SingleValueSetting: String]]
        typealias MultipleValueSettingsByPlatform =
            [ProjectModel.BuildSettings.Platform?: [ProjectModel.BuildSettings.MultipleValueSetting: [String]]]

        /// Target-specific single-value build settings declared in the manifest and that apply to the target itself.
        var targetSingleValueSettings: [BuildConfiguration: SingleValueSettingsByPlatform] = [:]

        /// Target-specific multiple-value build settings declared in the manifest and that apply to the target itself.
        var targetMultipleValueSettings: [BuildConfiguration: MultipleValueSettingsByPlatform] = [:]

        /// Target-specific single-value build settings that should be imparted to client targets (packages and projects).
        var impartedSingleValueSettings: [BuildConfiguration: SingleValueSettingsByPlatform] = [:]

        /// Target-specific multiple-value build settings that should be imparted to client targets (packages and projects).
        var impartedMultipleValueSettings: [BuildConfiguration: MultipleValueSettingsByPlatform] = [:]

        // MARK: - Convenience Methods

        /// Apply all settings to a ProjectModel.BuildSettings instance
        func apply(to buildSettings: inout ProjectModel.BuildSettings, for configuration: BuildConfiguration) {
            // Apply single value settings for all platforms
            if let singleValuesByPlatform = targetSingleValueSettings[configuration] {
                for (platform, singleValues) in singleValuesByPlatform {
                    for (setting, value) in singleValues {
                        if let platform = platform {
                            buildSettings[setting, platform] = value
                        } else {
                            buildSettings[setting] = value
                        }
                    }
                }
            }

            // Apply multiple value settings for all platforms
            if let multipleValuesByPlatform = targetMultipleValueSettings[configuration] {
                // First, collect all multiple-value settings that are being used
                var usedMultipleValueSettings = Set<ProjectModel.BuildSettings.MultipleValueSetting>()
                for (_, multipleValues) in multipleValuesByPlatform {
                    for (setting, _) in multipleValues {
                        usedMultipleValueSettings.insert(setting)
                    }
                }

                // Now apply the platform-specific values
                for (platform, multipleValues) in multipleValuesByPlatform {
                    for (setting, values) in multipleValues {
                        if let platform = platform {
                            // Get existing values (should now be initialized with inherited)
                            let existingValues = buildSettings[setting, platform] ?? ["$(inherited)"]
                            buildSettings[setting, platform] = existingValues + values
                        } else {
                            // Append to existing values instead of overwriting
                            let existingValues = buildSettings[setting] ?? ["$(inherited)"]
                            buildSettings[setting] = existingValues + values
                        }
                    }
                }
            }
        }

        /// Apply the imparted settings of one build configuration to a ProjectModel.BuildSettings instance
        func applyImparted(to buildSettings: inout ProjectModel.BuildSettings, for configuration: BuildConfiguration) {
            // Apply imparted single value settings for all platforms
            for (platform, singleValues) in impartedSingleValueSettings[configuration] ?? [:] {
                for (setting, value) in singleValues {
                    if let platform = platform {
                        buildSettings[setting, platform] = value
                    } else {
                        buildSettings[setting] = value
                    }
                }
            }

            // Apply imparted multiple value settings for all platforms
            for (platform, multipleValues) in impartedMultipleValueSettings[configuration] ?? [:] {
                for (setting, values) in multipleValues {
                    if let platform = platform {
                        let existingValues = buildSettings[setting, platform] ?? ["$(inherited)"]
                        buildSettings[setting, platform] = existingValues + values
                    } else {
                        let existingValues = buildSettings[setting] ?? ["$(inherited)"]
                        buildSettings[setting] = existingValues + values
                    }
                }
            }
        }
    }

    /// Target-specific build settings declared in the manifest and that apply to the target itself.
    ///
    /// Collect the build settings defined in the package manifest.
    /// Some of them apply *only* to the target itself, while others are also imparted to clients.
    /// Note that the platform is *optional*; unconditional settings have no platform condition.
    func computeAllBuildSettings(
        observabilityScope: ObservabilityScope,
        forRemotePackage: Bool
    ) throws -> AllBuildSettings {
        try self.computeAllBuildSettings(
            from: self.underlying.buildSettings.assignments,
            observabilityScope: observabilityScope,
            forRemotePackage: forRemotePackage
        )
    }

    /// The subset of a test module's manifest settings that also applies to its generated test runner.
    ///
    /// The runner only compiles a generated entry point, so compiler settings meant for the test module's own
    /// sources (e.g. `-module-alias`, `-warnings-as-errors`, defines) must not reach it. Like the native build
    /// system's synthesized entry point, the runner gets the linker settings, plus the Swift include paths and
    /// C++ interoperability mode it needs to import the test module.
    func computeTestRunnerBuildSettings(
        observabilityScope: ObservabilityScope,
        forRemotePackage: Bool
    ) throws -> AllBuildSettings {
        let preservedDeclarations: Set<PackageModel.BuildSettings.Declaration> = [
            .LINK_LIBRARIES,
            .LINK_FRAMEWORKS,
            .OTHER_LDFLAGS,
            .SWIFT_INCLUDE_PATHS,
            .ABSOLUTE_SWIFT_INCLUDE_PATHS,
        ]
        let assignments = self.underlying.buildSettings.assignments
        var runnerAssignments = assignments.filter { preservedDeclarations.contains($0.key) }

        if let swiftFlagAssignments = assignments[.OTHER_SWIFT_FLAGS] {
            let hasCxxInterop = swiftFlagAssignments.contains { assignment in
                assignment.values.contains { $0.hasPrefix("-cxx-interoperability-mode=") }
            }
            let runnerSwiftFlags = swiftFlagAssignments.compactMap {
                assignment -> PackageModel.BuildSettings.Assignment? in
                var assignment = assignment
                assignment.values = Self.swiftFlagsNeededToImportModule(
                    assignment.values,
                    includeCxxStandard: hasCxxInterop
                )
                return assignment.values.isEmpty ? nil : assignment
            }
            if !runnerSwiftFlags.isEmpty {
                runnerAssignments[.OTHER_SWIFT_FLAGS] = runnerSwiftFlags
            }
        }

        return try self.computeAllBuildSettings(
            from: runnerAssignments,
            observabilityScope: observabilityScope,
            forRemotePackage: forRemotePackage
        )
    }

    private static func swiftFlagsNeededToImportModule(
        _ flags: [String],
        includeCxxStandard: Bool
    ) -> [String] {
        var neededFlags: [String] = []
        var index = 0
        while index < flags.count {
            let flag = flags[index]
            let next = index + 1 < flags.count ? flags[index + 1] : nil
            if let next, flag == "-I" || (includeCxxStandard && flag == "-Xcc" && next.hasPrefix("-std=")) {
                neededFlags += [flag, next]
                index += 2
                continue
            }
            if (flag.hasPrefix("-I") && flag != "-I") || flag.hasPrefix("-cxx-interoperability-mode=") {
                neededFlags.append(flag)
            }
            index += 1
        }
        return neededFlags
    }

    private func computeAllBuildSettings(
        from assignments: [PackageModel.BuildSettings.Declaration: [PackageModel.BuildSettings.Assignment]],
        observabilityScope: ObservabilityScope,
        forRemotePackage: Bool
    ) throws -> AllBuildSettings {
        var allSettings = AllBuildSettings()

        for (declaration, settingsAssigments) in assignments.sorted(by: { $0.key < $1.key }) {
            for settingAssignment in settingsAssigments {
                // Create a build setting value; in some cases there
                // isn't a direct mapping to Swift Build build settings.
                let values: [String]
                let singleValueSetting: ProjectModel.BuildSettings.SingleValueSetting?
                let multipleValueSetting: ProjectModel.BuildSettings.MultipleValueSetting?

                switch declaration {
                case .LINK_FRAMEWORKS:
                    singleValueSetting = nil
                    multipleValueSetting = .OTHER_LDFLAGS
                    values = settingAssignment.values.flatMap { ["-framework", $0] }
                case .LINK_LIBRARIES:
                    singleValueSetting = nil
                    multipleValueSetting = .OTHER_LDFLAGS
                    values = settingAssignment.values.map { "-l\($0)" }
                case .HEADER_SEARCH_PATHS:
                    singleValueSetting = nil
                    multipleValueSetting = .HEADER_SEARCH_PATHS
                    values = try settingAssignment.values
                        .map { try RelativePath(validating: $0) }
                        .map { self.sourceDirAbsolutePath.appending($0).pathString }
                case .ABSOLUTE_HEADER_SEARCH_PATHS:
                    singleValueSetting = nil
                    multipleValueSetting = .HEADER_SEARCH_PATHS
                    values = settingAssignment.values
                case .SWIFT_INCLUDE_PATHS:
                    singleValueSetting = nil
                    multipleValueSetting = .SWIFT_INCLUDE_PATHS
                    values = try settingAssignment.values
                        .map { try RelativePath(validating: $0) }
                        .map { self.sourceDirAbsolutePath.appending($0).pathString }
                 case .ABSOLUTE_SWIFT_INCLUDE_PATHS:
                    singleValueSetting = nil
                    multipleValueSetting = .SWIFT_INCLUDE_PATHS
                    values = settingAssignment.values
                case .OTHER_SWIFT_FLAGS:
                    singleValueSetting = nil
                    multipleValueSetting = .OTHER_SWIFT_FLAGS
                    if forRemotePackage {
                        values = WarningControlFlags.filterSwiftWarningControlFlags(settingAssignment.values)
                    } else {
                        values = settingAssignment.values
                    }
                case .OTHER_CFLAGS, .OTHER_CPLUSPLUSFLAGS:
                    singleValueSetting = nil
                    multipleValueSetting = ProjectModel.BuildSettings.MultipleValueSetting(from: declaration)
                    if forRemotePackage {
                        values = WarningControlFlags.filterClangWarningControlFlags(settingAssignment.values)
                    } else {
                        values = settingAssignment.values
                    }
                default:
                    if declaration.allowsMultipleValues {
                        singleValueSetting = nil
                        multipleValueSetting = ProjectModel.BuildSettings.MultipleValueSetting(from: declaration)
                    } else {
                        singleValueSetting = ProjectModel.BuildSettings.SingleValueSetting(from: declaration)
                        multipleValueSetting = nil
                    }
                    values = settingAssignment.values
                }

                let (platforms, configurations) = settingAssignment.conditions.splitIntoConcreteConditions

                for platform in platforms {
                    let pifPlatform: ProjectModel.BuildSettings.Platform?
                    if let platform {
                        guard let computedPifPlatform = try? ProjectModel.BuildSettings.Platform(from: platform) else {
                            observabilityScope.logPIF(.warning, "Ignoring settings assignments for unknown platform '\(platform.name)'")
                            continue
                        }
                        pifPlatform = computedPifPlatform
                    } else {
                        pifPlatform = nil
                    }

                    for configuration in configurations {
                        if type == .prebuilt {
                            // Impart all the settings for prebuilts
                            if let multipleValueSetting {
                                allSettings.impartedMultipleValueSettings[configuration, default: [:]][pifPlatform, default: [:]][multipleValueSetting, default: []].append(contentsOf: values)
                            } else if let singleValueSetting {
                                allSettings.impartedSingleValueSettings[configuration, default: [:]][pifPlatform, default: [:]][singleValueSetting] = values.only
                            }
                        } else {
                            // Handle imparted settings for OTHER_LDFLAGS and prebuilts include paths (always multiple values)
                            // TODO: Do we realy need to impart OTHER_LDFLAGS?
                            if let multipleValueSetting = multipleValueSetting, multipleValueSetting == .OTHER_LDFLAGS {
                                allSettings.impartedMultipleValueSettings[configuration, default: [:]][pifPlatform, default: [:]][multipleValueSetting, default: []].append(contentsOf: values)
                            }

                            if let multipleValueSetting = multipleValueSetting {
                                // Handle multiple value settings
                                allSettings.targetMultipleValueSettings[configuration, default: [:]][pifPlatform, default: [:]][multipleValueSetting, default: []].append(contentsOf: values)
                            } else if let singleValueSetting = singleValueSetting, let singleValue = values.only {
                                // Handle single value settings
                                allSettings.targetSingleValueSettings[configuration, default: [:]][pifPlatform, default: [:]][singleValueSetting] = singleValue
                            }
                        }
                    }
                }
            }
        }
        return allSettings
    }
}

/// Specialization of `Module` for "system module" targets,
/// i.e. those that just provide information about a library already on the system.
extension SystemLibraryModule {
    /// Absolute path of the *module-map* file.
    var modulemapFileAbsolutePath: String {
        self.moduleMapPath.pathString
    }

    /// Returns pkgConfig result for a system library target.
    func pkgConfig(
        package: PackageGraph.ResolvedPackage,
        pkgConfigDirectories: [AbsolutePath],
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope
    ) throws -> (cFlags: [String], libs: [String]) {
        let diagnostics = ThreadSafeArrayStore<Basics.Diagnostic>()
        defer {
            for diagnostic in diagnostics.get() {
                observabilityScope.emit(diagnostic)
            }
        }

        let pkgConfigParsingScope = ObservabilitySystem({ _, diagnostic in
            diagnostics.append(diagnostic)
        }, outputStream: nil, logLevel: .debug).topScope.makeChildScope(description: "PkgConfig") {
            var packageMetadata = ObservabilityMetadata.packageMetadata(
                identity: package.identity,
                kind: package.manifest.packageKind
            )
            packageMetadata.moduleName = self.name
            return packageMetadata
        }

        let brewPrefix: AbsolutePath?
        // Normally PIF should be independent of the host OS, but in this case
        // we need to invoke a tool (pkg-config) installed on the host system by homebrew.
        if ProcessInfo.hostOperatingSystem == .macOS {
            let brewPath = if FileManager.default.fileExists(atPath: "/opt/brew") {
                "/opt/brew" // Legacy path for Homebrew.
            } else if FileManager.default.fileExists(atPath: "/opt/homebrew") {
                "/opt/homebrew" // Default path for Homebrew on Apple Silicon.
            } else {
                "/usr/local" // Fallback to default path for Homebrew.
            }

            brewPrefix = try? AbsolutePath(
                validating: UserDefaults.standard.string(forKey: "IDEHomebrewPrefixPath") ?? brewPath
            )
        } else {
            brewPrefix = nil
        }

        let pkgConfigResult = try? pkgConfigArgs(
            for: self,
            pkgConfigDirectories: pkgConfigDirectories,
            brewPrefix: brewPrefix,
            fileSystem: fileSystem,
            observabilityScope: pkgConfigParsingScope
        )
        guard let pkgConfigResult else { return ([], []) }

        let pkgConfig = (
            cFlags: pkgConfigResult.flatMap(\.cFlags),
            libs: pkgConfigResult.flatMap(\.libs)
        )
        return pkgConfig
    }
}

// MARK: - SwiftPM PackageGraph.ResolvedProduct Helpers

extension PackageGraph.ResolvedProduct {
    /// Returns the main module (aka, target) of this product, if any.
    var mainModule: PackageGraph.ResolvedModule? {
        self.modules.only { $0.type == self.type.targetType }
    }

    /// Returns the other modules of this product.
    var otherModules: [PackageGraph.ResolvedModule] {
        modules.filter { $0.isSourceModule && $0.type != self.type.targetType }
    }

    /// These are the kinds of products for whom one module is special
    /// (e.g., executables have one executable module, test bundles have one test module, etc).
    var isMainModuleProduct: Bool {
        switch self.type {
        case .executable, .snippet, .test:
            true
        case .library, .macro, .plugin:
            false
        }
    }

    /// Is this a "system library" product?
    /// Prebuilts have the same semantics as system libraries for this purpose.
    var isSystemLibraryProduct: Bool {
        switch self.modules.only?.type {
        case .systemModule, .prebuilt:
            true
        default:
            false
        }
    }

    var isExecutable: Bool {
        switch self.type {
        case .executable, .snippet:
            true
        case .library, .test, .plugin, .macro:
            false
        }
    }

    var isBinaryOnlyExecutableProduct: Bool {
        self.isExecutable && !self.hasSourceTargets
    }

    var hasSourceTargets: Bool {
        self.modules.anySatisfy { !$0.isBinary }
    }

    /// Returns the corresponding *system library* module, if this is a system library product.
    var systemModule: SystemLibraryModule? {
        guard self.isSystemLibraryProduct else { return nil }
        return (self.modules.only?.underlying as! SystemLibraryModule)
    }

    /// Returns the corresponding *plugin* module, if this is a plugin product.
    var pluginModules: [PackageModel.PluginModule]? {
        guard self.type == .plugin else { return nil }
        return self.modules.compactMap { $0.underlying as? PackageModel.PluginModule }
    }

    var c99name: String {
        self.name.spm_mangledToC99ExtendedIdentifier()
    }

    var libraryType: ProductType.LibraryType? {
        switch self.type {
        case .library(let libraryType):
            libraryType
        default:
            nil
        }
    }

    /// Shoud we link this product dependency?
    var isLinkable: Bool {
        switch self.type {
        case .library, .executable, .snippet, .test, .macro:
            true
        case .plugin:
            false
        }
    }

    /// Is this product dependency automatic?
    var isAutomatic: Bool {
        self.type == .library(.automatic)
    }

    var usesUnsafeFlags: Bool {
        get throws {
            try self.recursiveModuleDependencies().contains { $0.underlying.usesUnsafeFlags }
        }
    }
}

extension PackageGraph.ResolvedModule {
    func recursivelyTraverseTransitiveLinkageDependencies(
        includeDependenciesOfMacros: Set<ResolvedModule.ID>,
        toolsVersion: ToolsVersion,
        with block: (ResolvedModule.Dependency, Set<ProjectModel.PlatformFilter>) -> Void
    ) {
        [self].recursivelyTraverseTransitiveLinkageDependencies(
            includeDependenciesOfMacros: includeDependenciesOfMacros,
            toolsVersion: toolsVersion,
            with: block
        )
    }

    func addParseAsLibrarySettings(to settings: inout BuildSettings, toolsVersion: ToolsVersion, fileSystem: FileSystem) {
        if toolsVersion >= .vNext && [.executable, .snippet, .macro].contains(self.type) {
            // SE-0563: Starting with tools version vNext, SwiftPM no longer inspects the sources for `@main`;
            settings[.SWIFT_LIBRARIES_ONLY] = "NO"
            settings[.SWIFT_DISABLE_PARSE_AS_LIBRARY] = "YES"
        } else if toolsVersion > .v5_5 && [.executable, .snippet, .macro].contains(self.type) {
            let usesAtMainAttr = self.sources.paths.contains { sourcePath in
                (try? containsAtMain(fileSystem: fileSystem, path: sourcePath)) ?? false
            }
            if usesAtMainAttr {
                // Always pass -parse-as-library if @main is used
                settings[.SWIFT_LIBRARIES_ONLY] = "YES"
                settings[.SWIFT_DISABLE_PARSE_AS_LIBRARY] = "NO"
            } else {
                // Never pass -parse-as-library if @main isn't used, fall back to compiler heuristics
                settings[.SWIFT_LIBRARIES_ONLY] = "NO"
                settings[.SWIFT_DISABLE_PARSE_AS_LIBRARY] = "YES"
            }
        } else if [.library, .test].contains(self.type) {
            // Always pass -parse-as-library for libraries and tests
            settings[.SWIFT_LIBRARIES_ONLY] = "YES"
            settings[.SWIFT_DISABLE_PARSE_AS_LIBRARY] = "NO"
        }
    }
}

private enum PIFDependencyKey: Hashable {
    case module(PackageGraph.ResolvedModule.ID)
    case product(PackageGraph.ResolvedProduct.ID)
}

private enum PIFPlatformReachability: Equatable {
    case unconditionallyReachable
    case conditionallyReachable(Set<ProjectModel.PlatformFilter>)
    case unreachable

    init(filters: Set<ProjectModel.PlatformFilter>) {
        self = filters.isEmpty ? .unconditionallyReachable : .conditionallyReachable(filters)
    }

    var platformFilters: Set<ProjectModel.PlatformFilter> {
        switch self {
        case .unconditionallyReachable, .unreachable: []
        case .conditionallyReachable(let filters): filters
        }
    }

    func intersection(_ other: Self) -> Self {
        switch (self, other) {
        case (.unreachable, _), (_, .unreachable):
            return .unreachable
        case (.unconditionallyReachable, let rhs):
            return rhs
        case (let lhs, .unconditionallyReachable):
            return lhs
        case (.conditionallyReachable(let lhs), .conditionallyReachable(let rhs)):
            let intersection = lhs.intersection(rhs)
            return intersection.isEmpty ? .unreachable : .conditionallyReachable(intersection)
        }
    }

    func union(_ other: Self) -> Self {
        switch (self, other) {
        case (.unconditionallyReachable, _), (_, .unconditionallyReachable):
            return .unconditionallyReachable
        case (.unreachable, let rhs):
            return rhs
        case (let lhs, .unreachable):
            return lhs
        case (.conditionallyReachable(let lhs), .conditionallyReachable(let rhs)):
            return .conditionallyReachable(lhs.union(rhs))
        }
    }
}

extension Collection<PackageGraph.ResolvedModule> {
    /// Recursively applies a block to each of the linkage dependencies of the given module, in topological sort order.
    func recursivelyTraverseTransitiveLinkageDependencies(
        includeDependenciesOfMacros: Set<ResolvedModule.ID>,
        toolsVersion: ToolsVersion,
        with block: (ResolvedModule.Dependency, Set<ProjectModel.PlatformFilter>) -> Void
    ) {
        // Do not traverse into *macro* or *plugin* dependencies unless explicitly requested.
        // Macros run at compile time and their dependencies should not be linked into the client, unless a client includes their testable variant.
        // Plugins run at build time and their dependencies should not be linked into the client.
        func stopsTraversal(_ moduleDependency: ResolvedModule) -> Bool {
            switch moduleDependency.type {
            case .macro:
                !includeDependenciesOfMacros.contains(moduleDependency.id)
            case .plugin:
                true
            default:
                false
            }
        }

        // First determine the set of transitive linkage dependencies.
        var moduleIDsSeen: Set<ResolvedModule.ID> = []
        var productIDsSeen: Set<ResolvedProduct.ID> = []
        var visitOrder: [(dependency: ResolvedModule.Dependency, key: PIFDependencyKey)] = []

        func visitDependency(_ dependency: ResolvedModule.Dependency) {
            switch dependency {
            case .module(let moduleDependency, _):
                let (unseenModule, _) = moduleIDsSeen.insert(moduleDependency.id)
                guard unseenModule else { return }

                if !stopsTraversal(moduleDependency) {
                    for dependency in moduleDependency.dependencies {
                        visitDependency(dependency)
                    }
                }
                visitOrder.append((dependency, .module(moduleDependency.id)))

            case .product(let productDependency, let conditions):
                let (unseenProduct, _) = productIDsSeen.insert(productDependency.id)
                guard unseenProduct && !productDependency.isBinaryOnlyExecutableProduct else { return }
                visitOrder.append((dependency, .product(productDependency.id)))

                // We need to visit any binary modules to be able to add direct references to them to any client targets.
                // This is needed so that XCFramework processing always happens *prior* to building any client targets.
                for moduleDependency in productDependency.modules where moduleDependency.isBinary {
                    if moduleIDsSeen.contains(moduleDependency.id) { continue }
                    visitOrder.append((
                        .module(moduleDependency, conditions: conditions),
                        .module(moduleDependency.id)
                    ))
                }
            }
        }

        for dependency in self.flatMap(\.dependencies) {
            visitDependency(dependency)
        }

        // Next, determine the set of platform filters for the new dependency edges introduced when the transitive dependencies
        // are flattened.
        var reachability: [PIFDependencyKey: PIFPlatformReachability] = [:]
        var worklist: [(dependency: ResolvedModule.Dependency, reachability: PIFPlatformReachability)] = []

        func widenReachability(
            of dependency: ResolvedModule.Dependency,
            reachedVia incoming: PIFPlatformReachability
        ) {
            // Determine how the dependency is reachable via the current edge. Intersect this with
            // the reachability along the current path we're traversing.
            let edge = PIFPlatformReachability(
                filters: dependency.conditions.toPlatformFilter(toolsVersion: toolsVersion)
            )
            let reached = incoming.intersection(edge)

            let key: PIFDependencyKey = switch dependency {
            case .module(let moduleDependency, _): .module(moduleDependency.id)
            case .product(let productDependency, _): .product(productDependency.id)
            }

            // We may reach a dependency via multiple paths, in which case we should union the reachability along each.
            let widened = reachability[key]?.union(reached) ?? reached
            guard widened != reachability[key], widened != .unreachable else { return }
            reachability[key] = widened

            // Add transitive dependencies to the worklist.
            worklist.append((dependency, widened))
        }

        for dependency in self.flatMap(\.dependencies) {
            widenReachability(of: dependency, reachedVia: .unconditionallyReachable)
        }
        while let (dependency, reachedVia) = worklist.popLast() {
            switch dependency {
            case .module(let moduleDependency, _):
                guard !stopsTraversal(moduleDependency) else { continue }
                for dependency in moduleDependency.dependencies {
                    widenReachability(of: dependency, reachedVia: reachedVia)
                }

            case .product(let productDependency, _):
                guard !productDependency.isBinaryOnlyExecutableProduct else { continue }
                for moduleDependency in productDependency.modules where moduleDependency.isBinary {
                    widenReachability(of: .module(moduleDependency, conditions: []), reachedVia: reachedVia)
                }
            }
        }

        for (dependency, key) in visitOrder {
            guard let reached = reachability[key] else { continue }
            block(dependency, reached.platformFilters)
        }
    }
}

// MARK: - SwiftPM TSCUtility Helpers

extension TSCUtility.Version {
    var isPrerelease: Bool {
        !self.prereleaseIdentifiers.isEmpty
    }

    var hasBuildMetadata: Bool {
        !self.buildMetadataIdentifiers.isEmpty
    }

    var stringRepresentation: String {
        self.description
    }
}

// MARK: - Swift Build ProjectModel Helpers

/// Helpful for logging.
extension ProjectModel.GUID: @retroactive CustomStringConvertible  {
    public var description: String {
        value
    }
}

extension ProjectModel.BuildSettings {
    subscript(_ setting: MultipleValueSetting, default defaultValue: [String]) -> [String] {
        get { self[setting] ?? defaultValue }
        set { self[setting] = newValue }
    }
}

/// Helpers for building custom PIF targets by `PackagePIFBuilder` clients.
extension ProjectModel.Project {
    @discardableResult
    public mutating func addTarget(
        packageProductId: String,
        packageProductName: String,
        productType: ProjectModel.Target.ProductType
    ) throws -> WritableKeyPath<ProjectModel.Project, ProjectModel.Target> {
        let targetKeyPath = try self.addTarget { _ in
            ProjectModel.Target(
                id: PackagePIFBuilder.targetGUID(forProductName: packageProductName, withId: packageProductId),
                productType: productType,
                name: packageProductName,
                productName: packageProductName
            )
        }
        return targetKeyPath
    }

    @discardableResult
    public mutating func addTarget(
        packageModuleName: String,
        productType: ProjectModel.Target.ProductType
    ) throws -> WritableKeyPath<ProjectModel.Project, ProjectModel.Target> {
        let targetKeyPath = try self.addTarget { _ in
            ProjectModel.Target(
                id: PackagePIFBuilder.targetGUID(forModuleName: packageModuleName),
                productType: productType,
                name: packageModuleName,
                productName: packageModuleName
            )
        }
        return targetKeyPath
    }
}

extension ProjectModel.BuildSettings {
    /// Internal helper function that appends list of string values to a declaration.
    /// If a platform is specified, then the values are appended to the `platformSpecificSettings`,
    /// otherwise they are appended to the platform-neutral settings.
    ///
    /// Note that this restricts the settings that can be set by this function to those that can have platform-specific
    /// values, i.e. those in `ProjectModel.BuildSettings.Declaration`. If a platform is specified,
    /// it must be one of the known platforms in `ProjectModel.BuildSettings.Platform`.
}


extension ProjectModel.BuildSettings.Platform {
    enum Error: Swift.Error {
        case unknownPlatform(String)
    }

    init(from platform: PackageModel.Platform) throws {
        self = switch platform {
        case .macOS: .macOS
        case .macCatalyst: .macCatalyst
        case .iOS: .iOS
        case .tvOS: .tvOS
        case .watchOS: .watchOS
        case .visionOS: .xrOS
        case .driverKit: .driverKit
        case .linux: .linux
        case .android: .android
        case .windows: .windows
        case .wasi: .wasi
        case .openbsd: .openbsd
        case .freebsd: .freebsd
        default: throw Error.unknownPlatform(platform.name)
        }
    }
}

extension ProjectModel.BuildSettings {
    /// Configure necessary settings for a *dynamic library* or *framework*.
    mutating func configureDynamicSettings(
        product: PackageModel.Product?,
        productName: String,
        targetName: String,
        packageIdentity: PackageIdentity,
        packageName: String?,
        createDylibForDynamicProducts: Bool,
        installPath: String,
        delegate: PackagePIFBuilder.BuildDelegate,
    ) {
        let productBundleIdentifier = "\(packageIdentity).\(productName)"

        self[.TARGET_NAME] = targetName
        self[.TARGET_TEMP_DIR_SUFFIX] = "-t"
        self[.PRODUCT_NAME] = productName
        self[.PRODUCT_MODULE_NAME] = productName
        self[.PRODUCT_BUNDLE_IDENTIFIER] = productBundleIdentifier.spm_mangledToBundleIdentifier()
        self[.SWIFT_PACKAGE_NAME] = packageName ?? nil

        if createDylibForDynamicProducts {
            // This should really be swift-build defaults set in the .xcspec files, but changing that requires
            // some extensive testing to ensure xcode projects are not affected.
            // So for now lets just force it here.
            self[.EXECUTABLE_PREFIX] = "lib"
            self[.EXECUTABLE_PREFIX, Platform.windows] = ""
        }

        // Are we building a framework?
        if !createDylibForDynamicProducts {
            // Disambiguate the framework's name for automatic library products so the built.
            // We deliberately scope this to automatic products to match the
            // previous PIF builder behavior
            if let product, product.type == .library(.automatic) {
                self[.PRODUCT_NAME] = PackagePIFBuilder.computePackageProductFrameworkName(productName: productName)
            }

            // Apply delegate overrides for *executable name* and *bundle identifier prefix* on frameworks.
            // This can be used by SwiftPM clients to disambiguate framework names and bundle IDs, if necessary.
            if let product {
                if let customProductName = delegate.customProductName(forFramework: product) {
                    self[.PRODUCT_NAME] = customProductName
                }
                if let customBundleIdPrefix = delegate.customBundleIdentifierPrefix(forFramework: product) {
                    self[.PRODUCT_BUNDLE_IDENTIFIER] = "\(customBundleIdPrefix)\(productBundleIdentifier)"
                        .spm_mangledToBundleIdentifier()
                }
            }

            self[.GENERATE_INFOPLIST_FILE] = "YES"
            // If the built framework is named same as one of the target in the package,
            // it can be picked up automatically during indexing since the build system always adds a -F flag
            // to the built products dir.
            // To avoid this problem, we build all package frameworks in a subdirectory.
            self[.TARGET_BUILD_DIR] = "$(TARGET_BUILD_DIR)/PackageFrameworks"

            // Set the project and marketing version for the framework because the app store requires these to be
            // present.
            // The AppStore requires bumping the project version when ingesting new builds but that's for top-level apps
            // and not frameworks embedded inside it.
            self[.MARKETING_VERSION] = "1.0" // Version
            self[.CURRENT_PROJECT_VERSION] = "1" // Build
        }

        // Might set install path depending on build delegate.
        if delegate.shouldSetInstallPathForDynamicLib(productName: productName) {
            self[.SKIP_INSTALL] = "NO"
            self[.INSTALL_PATH] = installPath
        }
    }
}

extension ProjectModel.BuildSettings.SingleValueSetting {
    init?(from declaration: PackageModel.BuildSettings.Declaration) {
        switch declaration {
        case .SWIFT_VERSION:
            self = .SWIFT_VERSION
        case .SWIFT_OBJC_BRIDGING_HEADER:
            self = .SWIFT_OBJC_BRIDGING_HEADER
        case .SWIFT_BRIDGING_HEADER_IS_INTERNAL:
            self = .SWIFT_BRIDGING_HEADER_IS_INTERNAL
        default:
            return nil
        }
    }
}

extension ProjectModel.BuildSettings.MultipleValueSetting {
    init?(from declaration: PackageModel.BuildSettings.Declaration) {
        switch declaration {
        case .SWIFT_ACTIVE_COMPILATION_CONDITIONS:
            self = .SWIFT_ACTIVE_COMPILATION_CONDITIONS
        case .OTHER_SWIFT_FLAGS:
            self = .OTHER_SWIFT_FLAGS
        case .GCC_PREPROCESSOR_DEFINITIONS:
            self = .GCC_PREPROCESSOR_DEFINITIONS
        case .HEADER_SEARCH_PATHS:
            self = .HEADER_SEARCH_PATHS
        case .SWIFT_INCLUDE_PATHS:
            self = .SWIFT_INCLUDE_PATHS
        case .OTHER_CFLAGS:
            self = .OTHER_CFLAGS
        case .OTHER_CPLUSPLUSFLAGS:
            self = .OTHER_CPLUSPLUSFLAGS
        case .OTHER_LDFLAGS:
            self = .OTHER_LDFLAGS
        default:
            return nil
        }
    }
}

// MARK: - ObservabilityScope Helpers

extension ObservabilityScope {
    /// Logs an informational PIF message (intended for developers, not end users).
    func logPIF(
        _ severity: Diagnostic.Severity = .debug,
        indent: UInt = 0,
        _ message: String,
        sourceFile: StaticString = #fileID,
        sourceLine: UInt = #line
    ) {
        var metadata = ObservabilityMetadata()
        metadata.sourceLocation = SourceLocation(sourceFile, sourceLine)

        let indentation = String(repeating: "  ", count: Int(indent))
        let message = "PIF: \(indentation)\(message)"

        let diagnostic = Diagnostic(severity: severity, message: message, metadata: metadata)
        self.emit(diagnostic)
    }
}

extension ObservabilityMetadata {
    public var sourceLocation: SourceLocation? {
        get {
            self[SourceLocationKey.self]
        }
        set {
            self[SourceLocationKey.self] = newValue
        }
    }

    private enum SourceLocationKey: Key {
        typealias Value = SourceLocation
    }
}

public struct SourceLocation: Sendable {
    public let file: StaticString
    public let line: UInt

    public init(_ file: StaticString, _ line: UInt) {
        precondition(file.description.hasContent)

        self.file = file
        self.line = line
    }
}

// MARK: - General Helpers

extension SourceControlURL {
    init(fileURLWithPath path: AbsolutePath) {
        let fileURL = Foundation.URL(fileURLWithPath: path.pathString)
        self.init(fileURL.description)
    }
}

extension String {
    /// Returns the path extension from a `String`.
    var pathExtension: String {
        (self as NSString).pathExtension
    }
}

extension Optional {
    func unwrap(
        orAssert message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) -> Wrapped {
        if let unwrapped = self {
            unwrapped
        } else {
            fatalError(message(), file: file, line: line)
        }
    }

    @discardableResult
    mutating func lazilyInitialize(
        _ initializer: () -> Wrapped
    ) -> Wrapped {
        if let result = self {
            return result
        } else {
            let result = initializer()
            self = .some(result)
            return result
        }
    }

    @discardableResult
    mutating func lazilyInitializeAndMutate<R>(
        initialValue initializer: @autoclosure () -> Wrapped,
        mutator: (inout Wrapped) throws -> R
    ) rethrows -> R {
        if self == nil {
            self = .some(initializer())
        }
        return try mutator(&self!)
    }
}

extension Sequence {
    /// Evaluates `predicate` on each element in the collection.
    /// If exactly 1 element returns `true` return that element.
    /// Returns the *only* element in the sequence satisfying the specified predicate.
    ///
    /// **Complexity**.  O(n), where n is the length of the sequence.
    func only(where predicate: (Element) throws -> Bool) rethrows -> Element? {
        var match: Element?
        for candidate in self {
            if try predicate(candidate) {
                if match == nil {
                    match = candidate
                } else {
                    return nil
                }
            }
        }
        return match
    }
}

extension Collection {
    /// Positive sense of `isEmpty`.
    var hasContent: Bool {
        !self.isEmpty
    }

    var only: Element? {
        (count == 1) ? first : nil
    }

    func anySatisfy(_ predicate: (Element) throws -> Bool) rethrows -> Bool {
        try contains(where: predicate)
    }

    /// For example: `people.sorted(on: \.name)`.
    func sorted(on projection: (Element) -> some Comparable) -> [Element] {
        self.sorted(on: projection, by: <)
    }

    /// For example: `people.sorted(on: \.name, comparator: >)`.
    func sorted<T>(on projection: (Element) -> T, by comparator: (T, T) -> Bool) -> [Element] {
        self.sorted { lhs, rhs in
            comparator(projection(lhs), projection(rhs))
        }
    }
}

extension Array {
    func prepending(_ newElement: Element) -> [Element] {
        [newElement] + self
    }
}

extension UserDefaults {
    func bool(forKey key: String, defaultValue: Bool) -> Bool {
        if self.object(forKey: key) != nil {
            self.bool(forKey: key)
        } else {
            defaultValue
        }
    }
}

