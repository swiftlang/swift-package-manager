//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import ArgumentParser

public import struct Basics.AbsolutePath
public import enum Basics.ConfigurableEnvVar
public import var Basics.localFileSystem
public import enum Basics.TestingLibrary
public import struct Basics.Triple
public import struct Basics.Environment
import struct Basics.Diagnostic
import class Basics.ObservabilityScope

public import struct Foundation.URL

public import enum PackageModel.BuildConfiguration
public import struct PackageModel.BuildFlags
public import struct PackageModel.BuildCacheConfiguration
public import struct PackageModel.EnabledSanitizers
public import class PackageModel.Manifest
public import struct PackageModel.PackageIdentity
public import enum PackageModel.Sanitizer
@_spi(SwiftPMInternal) public import struct PackageModel.SwiftSDK

public import enum PackageModel.TraitConfiguration

package import enum SBOMModel.Filter
package import enum SBOMModel.Spec
package import enum SBOMModel.SBOMCommandError

public import struct SPMBuildCore.BuildParameters
public import struct SPMBuildCore.BuildSystemProvider

import struct TSCBasic.StringError

import struct TSCUtility.Version

public import Foundation
public import class Workspace.Workspace
public import struct Workspace.WorkspaceConfiguration

public struct GlobalOptions: ParsableArguments {
    public init() {}

    @OptionGroup(title: "Paths & Locations")
    public var locations: LocationOptions

    @OptionGroup(title: "Caching")
    public var caching: CachingOptions

    @OptionGroup(title: "Build Caching")
    public var buildCaching: BuildCachingOptions

    @OptionGroup(title: "Logging")
    public var logging: LoggingOptions

    @OptionGroup(title: "Security")
    public var security: SecurityOptions

    @OptionGroup(title: "Resolution")
    public var resolver: ResolverOptions

    @OptionGroup(title: "Build Options")
    public var build: BuildOptions

    @OptionGroup(title: "Build Options")
    public var linker: LinkerOptions

    @OptionGroup(title: "Trait Options")
    public var traits: TraitOptions
}

public struct LocationOptions: ParsableArguments {
    public init() {}

    @Option(
        name: .customLong("package-path"),
        help: "Specify the package path to operate on (default current directory). This changes the working directory before any other operation.",
        completion: .directory
    )
    public var packageDirectory: AbsolutePath?

    @Option(name: .customLong("cache-path"), help: "Specify the shared cache directory path.", completion: .directory)
    public var cacheDirectory: AbsolutePath?

    @Option(
        name: .customLong("config-path"),
        help: "Specify the shared configuration directory path.",
        completion: .directory
    )
    public var configurationDirectory: AbsolutePath?

    @Option(
        name: .customLong("security-path"),
        help: "Specify the shared security directory path.",
        completion: .directory
    )
    public var securityDirectory: AbsolutePath?

    /// The custom .build directory, if provided.
    @Option(
        name: .customLong("scratch-path"),
        help: "Specify a custom scratch directory path. (default .build)",
        completion: .directory
    )
    var _scratchDirectory: AbsolutePath?

    @Option(name: .customLong("build-path"), help: .hidden)
    var _deprecated_buildPath: AbsolutePath?

    var scratchDirectory: AbsolutePath? {
        self._scratchDirectory ?? self._deprecated_buildPath
    }

    /// The path to the file containing multiroot package data. This is currently Xcode's workspace file.
    @Option(name: .customLong("multiroot-data-file"), help: .hidden, completion: .directory)
    public var multirootPackageDataFile: AbsolutePath?

    /// The path to the compilation destination describing the JSON file.
    @Option(name: .customLong("destination"), help: .hidden, completion: .directory)
    public var customCompileDestination: AbsolutePath?

    @Option(name: .customLong("experimental-swift-sdks-path"), help: .hidden, completion: .directory)
    public var deprecatedSwiftSDKsDirectory: AbsolutePath?

    /// The path to the directory containing installed Swift SDKs.
    @Option(
        name: .customLong("swift-sdks-path"),
        help: "Path to the directory containing installed Swift SDKs.",
        completion: .directory
    )
    public var swiftSDKsDirectory: AbsolutePath?

    @Option(
        name: .customLong("toolset"),
        help: """
            Specify a toolset JSON file to use when building for the target platform. \
            Use the option multiple times to specify more than one toolset. Toolsets will be merged in the order \
            they're specified into a single final toolset for the current build.
            """,
        completion: .file(extensions: [".json"])
    )
    public var toolsetPaths: [AbsolutePath] = []

    @Option(
        name: .customLong("pkg-config-path"),
        help:
        """
        Specify alternative path to search for pkg-config `.pc` files. Use the option multiple times to
        specify more than one path.
        """,
        completion: .directory
    )
    public var pkgConfigDirectories: [AbsolutePath] = []

    @Option(
        help: .init("Specify alternate path to search for resources required for SwiftPM to operate. (default: <Toolchain Directory>/usr/share/pm)", visibility: .hidden),
        completion: .directory
    )
    public var packageManagerResourcesDirectory: AbsolutePath?

    @Flag(name: .customLong("ignore-lock"), help: .hidden)
    public var ignoreLock: Bool = false

    @Flag(name: .customLong("experimental-skip-acquiring-lock"), help: .hidden)
    public var skipAcquiringLock: Bool = false

    /// When set, an explicitly provided `--package-path` is used as the package root verbatim,
    /// without resolving symbolic links, and sources paths are not resolved. Intended for BSP clients
    /// like SourceKit-LSP which want to independently reference a symlinked source file and its
    /// original path.
    @Flag(name: .customLong("experimental-skip-resolving-package-paths"), help: .hidden)
    public var skipResolvingPackagePaths: Bool = false
}

public struct CachingOptions: ParsableArguments {
    public init() {}

    /// Disables package caching.
    @Flag(name: .customLong("dependency-cache"),
        inversion: .prefixedEnableDisable,
        help: "Determines whether dependency fetching uses a shared cache."
    )
    public var useDependenciesCache: Bool = true

    /// Disables manifest caching.
    @Flag(name: .customLong("disable-package-manifest-caching"), help: .hidden)
    public var shouldDisableManifestCaching: Bool = false

    /// Whether to enable `llbuild` manifest caching.
    @Flag(name: .customLong("build-manifest-caching"), inversion: .prefixedEnableDisable)
    public var cacheBuildManifest: Bool = true

    /// Disables manifest caching.
    @Option(
        name: .customLong("manifest-cache"),
        help: "Caching mode of Package.swift manifests. Valid values are: (shared: shared cache, local: package's build directory, none: disabled)"
    )
    public var manifestCachingMode: ManifestCachingMode = .shared

    public enum ManifestCachingMode: String, ExpressibleByArgument {
        case none
        case local
        case shared

        public init?(argument: String) {
            self.init(rawValue: argument)
        }
    }

    /// Whether to use prebuilt `swift-syntax` libraries.
    @Flag(name: .customLong("experimental-prebuilts"),
          inversion: .prefixedEnableDisable,
          help: "Determines whether macros use prebuilt swift-syntax libraries.")
    public var usePrebuilts: Bool = true

    /// A hidden option to override the prebuilts' download location for testing.
    @Option(
        name: .customLong("experimental-prebuilts-download-url"),
        help: .hidden
    )
    public var prebuiltsDownloadURL: String?

    @Option(
        name: .customLong("experimental-prebuilts-root-cert"),
        help: .hidden
    )
    public var prebuiltsRootCertPath: String?
}

public struct BuildCachingOptions: ParsableArguments {
    public init() {}

    @Flag(
        name: .customLong("build-caching"),
        inversion: .prefixedEnableDisable,
        help: "Enable or disable the build cache."
    )
    public var enableBuildCache: Bool?

    @Option(
        name: .customLong("build-cache-path"),
        help: "The path to the build cache.",
        completion: .directory
    )
    public var path: AbsolutePath?

    @Option(
        name: .customLong("build-cache-size-limit"),
        help: "Limit the build cache size, either as an absolute size (e.g. '10G') or as a percentage of available disk space (e.g. '50%')."
    )
    public var sizeLimit: BuildCacheConfiguration.SizeLimit?

    @Flag(
        name: .customLong("build-cache-diagnostic-remarks"),
        inversion: .prefixedEnableDisable,
        help: "Enable or disable diagnostic remarks about build cache hits and misses."
    )
    public var enableDiagnosticRemarks: Bool?

    @Option(
        name: .customLong("experimental-build-cache-plugin-path"),
        help: "The path to an LLVM-compatible build cache plugin.",
        completion: .directory
    )
    public var pluginPath: AbsolutePath?

    @Option(
        name: .customLong("experimental-build-cache-remote-service-path"),
        help: "The path to a remote build cache service.",
        completion: .directory
    )
    public var remoteServicePath: AbsolutePath?

    @Flag(
        name: .customLong("build-cache-prefix-mapping"),
        inversion: .prefixedEnableDisable,
        help: "Enable or disable prefix mapping, allowing copies of a package at different paths to share cached outputs."
    )
    public var enablePrefixMapping: Bool?

    public func resolved() throws -> BuildCacheConfiguration {
        .init(
            enabled: self.enableBuildCache,
            casPath: self.path,
            sizeLimit: self.sizeLimit,
            enableDiagnosticRemarks: self.enableDiagnosticRemarks,
            remoteServicePath: self.remoteServicePath,
            pluginPath: self.pluginPath,
            enablePrefixMapping: self.enablePrefixMapping
        )
    }
}

public struct LoggingOptions: ParsableArguments {
    public init() {}

    /// The verbosity of informational output.
    @Flag(name: .shortAndLong, help: "Increase verbosity to include informational output.")
    public var verbose: Bool = false

    /// The verbosity of informational output.
    @Flag(name: [.long, .customLong("vv")], help: "Increase verbosity to include debug output.")
    public var veryVerbose: Bool = false

    /// Whether logging output should be limited to `.error`.
    @Flag(name: .shortAndLong, help: "Decrease verbosity to only include error output.")
    public var quiet: Bool = false

    @Flag(name: .customLong("color-diagnostics"),
          inversion: .prefixedNo,
          help:
            """
            Determines whether color diagnostics appear when printing to a TTY.
            By default, the terminal enables color diagnostics when connected to a TTY and disables them otherwise.
            """)
    public var colorDiagnostics: Bool = ProcessInfo.processInfo.environment["NO_COLOR"] == nil
}

public struct SecurityOptions: ParsableArguments {
    public init() {}

    /// Disables sandboxing when running subprocesses.
    @Flag(name: .customLong("disable-sandbox"), help: "Disable the sandbox when executing subprocesses.")
    public var shouldDisableSandbox: Bool = false

    /// Force usage of the .netrc file even in cases where other credential stores are preferred.
    @Flag(name: .customLong("netrc"), help: "Use netrc file even in cases where other credential stores are preferred.")
    public var forceNetrc: Bool = false

    /// Whether to load .netrc files for authenticating with remote servers
    /// when downloading binary artifacts. This has no effects on registry
    /// communications.
    @Flag(
        inversion: .prefixedEnableDisable,
        exclusivity: .exclusive,
        help: "Determines whether SwiftPM loads credentials from a netrc file."
    )
    public var netrc: Bool = true

    /// The path to the .netrc file used when `netrc` is `true`.
    @Option(
        name: .customLong("netrc-file"),
        help: "Specify the netrc file path.",
        completion: .file()
    )
    public var netrcFilePath: AbsolutePath?

    /// Whether to use keychain for authenticating with remote servers
    /// when downloading binary artifacts. This has no effects on registry
    /// communications.
    #if canImport(Security)
    @Flag(
        inversion: .prefixedEnableDisable,
        exclusivity: .exclusive,
        help: "Determines whether SwiftPM searches for credentials in the macOS keychain."
    )
    public var keychain: Bool = true
    #else
    @Flag(
        inversion: .prefixedEnableDisable,
        exclusivity: .exclusive,
        help: .hidden
    )
    public var keychain: Bool = false
    #endif

    @Option(name: .customLong("resolver-fingerprint-checking"))
    public var fingerprintCheckingMode: WorkspaceConfiguration.CheckingMode = .strict

    @Option(name: .customLong("resolver-signing-entity-checking"))
    public var signingEntityCheckingMode: WorkspaceConfiguration.CheckingMode = .warn

    @Flag(
        inversion: .prefixedEnableDisable,
        exclusivity: .exclusive,
        help: "Determines whether SwiftPM validates signatures on package releases downloaded from the registry."
    )
    public var signatureValidation: Bool = true
}

public struct ResolverOptions: ParsableArguments {
    public init() {}

    /// Enable prefetching in the resolver, which kicks off parallel git cloning.
    @Flag(name: .customLong("prefetching"), inversion: .prefixedEnableDisable)
    public var shouldEnableResolverPrefetching: Bool = true

    /// Use Package.resolved file for resolving dependencies.
    @Flag(
        name: [.long, .customLong("disable-automatic-resolution"), .customLong("only-use-versions-from-resolved-file")],
        help: "Only use versions from the Package.resolved file and fail resolution if it is out-of-date."
    )
    public var forceResolvedVersions: Bool = false

    /// Skip updating dependencies from their remote during a resolution.
    @Flag(name: .customLong("skip-update"), help: "Skip updating dependencies from their remote during a resolution.")
    public var skipDependencyUpdate: Bool = false

    @Flag(help: "Define automatic transformation of source control based dependencies to registry based ones.")
    public var sourceControlToRegistryDependencyTransformation: SourceControlToRegistryDependencyTransformation?

    /// Enables pruning unused dependencies to omit redundant calculations during resolution, and each phase thereafter.
    /// Hidden from the generated help text because this feature is currently only being considered for traits.
    @Flag(
        name: .customLong("experimental-prune-unused-dependencies"),
        help: ArgumentHelp(
            "Enables the ability to prune unused dependencies of the package to avoid redundant loads during resolution.",
            visibility: .hidden
        )
    )
    public var pruneDependencies: Bool = false

    /// Enables the multiple-major-versions prototype: resolve and build several major versions of the same package
    /// side by side, each under a major-scoped identity (e.g. `pkg@1`, `pkg@2`). Off by default, in which case
    /// requirements on different majors of one package remain an ordinary resolution error.
    @Flag(
        name: .customLong("experimental-multiple-major-versions"),
        help: ArgumentHelp(
            "Resolve and build multiple major versions of the same package side by side (prototype).",
            visibility: .hidden
        )
    )
    public var enableMultipleMajorVersions: Bool = false

    @Option(help: "Default registry URL to use, instead of the registries.json configuration file.")
    public var defaultRegistryURL: URL?

    public enum SourceControlToRegistryDependencyTransformation: EnumerableFlag {
        case disabled
        case identity
        case swizzle

        public static func name(for value: Self) -> NameSpecification {
            switch value {
            case .disabled:
                return .customLong("disable-scm-to-registry-transformation")
            case .identity:
                return .customLong("use-registry-identity-for-scm")
            case .swizzle:
                return .customLong("replace-scm-with-registry")
            }
        }

        public static func help(for value: SourceControlToRegistryDependencyTransformation) -> ArgumentHelp? {
            switch value {
            case .disabled:
                return "Disable source control to registry transformation."
            case .identity:
                return "Look up source control dependencies in the registry and use their registry identity when possible to help deduplicate across the two origins."
            case .swizzle:
                return "Look up source control dependencies in the registry and use the registry to retrieve them instead of source control when possible."
            }
        }
    }
}

public struct BuildOptions: ParsableArguments {
    public init() {}

    /// Build the configuration.
    @Option(name: .shortAndLong, help: "Build with the specified configuration.")
    public var configuration: BuildConfiguration?

    @Option(
        name: .customLong("Xcc", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: "Pass flag through to all C compiler invocations."
    )
    var cCompilerFlags: [String] = []

    @Option(
        name: .customLong("Xswiftc", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: "Pass flag through to all Swift compiler invocations."
    )
    var swiftCompilerFlags: [String] = []

    @Option(
        name: .customLong("Xlinker", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: "Pass flag through to all linker invocations."
    )
    var linkerFlags: [String] = []

    @Option(
        name: .customLong("Xcxx", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: "Pass flag through to all C++ compiler invocations."
    )
    var cxxCompilerFlags: [String] = []

    @Option(
        name: .customLong("Xxcbuild", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: ArgumentHelp(
            "Ignored; `--build-system xcode` is no longer supported.",
            visibility: .hidden
        )
    )
    var _ignoredXcbuildFlags: [String] = []

    @Option(
        name: .customLong("Xbuild-tools-swiftc", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: ArgumentHelp(
            "Pass flag to Swift compiler invocations for build-time executables (manifest and plugins).",
            visibility: .hidden
        )
    )
    public var _buildToolsSwiftCFlags: [String] = []

    @Option(
        name: .customLong("Xmanifest", withSingleDash: true),
        parsing: .unconditionalSingleValue,
        help: ArgumentHelp(
            "Pass flag to the manifest build invocation. Deprecated: use '-Xbuild-tools-swiftc' instead.",
            visibility: .hidden
        )
    )
    public var _deprecated_manifestFlags: [String] = []

    var manifestFlags: [String] {
        self._deprecated_manifestFlags.isEmpty ?
            self._buildToolsSwiftCFlags :
            self._deprecated_manifestFlags
    }

    var pluginSwiftCFlags: [String] {
        self._buildToolsSwiftCFlags
    }

    public var buildFlags: BuildFlags {
        BuildFlags(
            cCompilerFlags: self.cCompilerFlags.constructBuildFlags(source: .commandLineOptions),
            cxxCompilerFlags: self.cxxCompilerFlags.constructBuildFlags(source: .commandLineOptions),
            swiftCompilerFlags: self.swiftCompilerFlags.constructBuildFlags(source: .commandLineOptions),
            linkerFlags: self.linkerFlags.constructBuildFlags(source: .commandLineOptions)
        )
    }

    /// The compilation destination’s target triple.
    @Option(name: .customLong("triple"), transform: Triple.init)
    public var customCompileTriple: Triple?

    /// The path to the compilation destination’s SDK.
    @Option(name: .customLong("sdk"))
    public var customCompileSDK: AbsolutePath?

    /// The path to the compilation destination’s toolchain.
    @Option(name: .customLong("toolchain"))
    public var customCompileToolchain: AbsolutePath?

    /// The architectures to compile for.
    @Option(
        name: .customLong("arch"),
        help: ArgumentHelp(
            "Build the package for the specified architectures.",
            visibility: .hidden
        )
    )
    public var architectures: [String] = []

    @Option(name: .customLong("experimental-swift-sdk"), help: .hidden)
    public var deprecatedSwiftSDKSelector: String?

    /// Filter for selecting a specific Swift SDK to build with.
    @Option(
        name: .customLong("swift-sdk"),
        help: "Filter for selecting a specific Swift SDK to build with."
    )
    public var swiftSDKSelector: String?

    /// Which compile-time sanitizers should be enabled.
    @Option(
        name: .customLong("sanitize"),
        help: "Turn on runtime checks for erroneous behavior."
    )
    public var sanitizers: [Sanitizer] = []

    public var enabledSanitizers: EnabledSanitizers {
        EnabledSanitizers(Set(sanitizers))
    }

    @Flag(help: "Determines whether to automatically index while building.")
    public var indexStoreMode: StoreMode = .autoIndexStore

    /// Instead of building the target, perform the minimal amount of work to prepare it for indexing.
    ///
    /// This builds Swift module files for all dependencies but skips generation of object files. It also continues
    /// building modules in the presence of compilation errors.
    @Flag(name: .customLong("experimental-prepare-for-indexing"), help: .hidden)
    var prepareForIndexing: Bool = false

    /// Don't pass `-experimental-lazy-typecheck` during preparation.
    ///
    /// This is intended as a workaround if lazy type checking is causing compiler crashes.
    ///
    /// Only applicable in conjunction with `--experimental-prepare-for-indexing`.
    @Flag(name: .customLong("experimental-prepare-for-indexing-no-lazy"), help: .hidden)
    var prepareForIndexingNoLazy: Bool = false

    /// The hidden option to allow XCFrameworks on Linux.
    @Flag(
        name: .customLong("experimental-xcframeworks-on-linux"),
        help: .hidden
    )
    public var enableXCFrameworksOnLinux: Bool = false

    /// Whether to enable generation of `.swiftinterface`s alongside `.swiftmodule`s.
    @Flag(name: .customLong("enable-parseable-module-interfaces"))
    public var shouldEnableParseableModuleInterfaces: Bool = false

    /// The number of jobs for `llbuild` to start (aka the number of `schedulerLanes`).
    @Option(name: .shortAndLong, help: "The number of jobs to spawn in parallel during the build process.")
    public var jobs: UInt32 = UInt32(ProcessInfo.processInfo.activeProcessorCount)

    /// Whether to use the integrated Swift driver rather than shelling out
    /// to a separate process.
    @Flag()
    // This flag is deprecated but can't indicate so in the Swift Argument Parser until https://github.com/apple/swift-argument-parser/issues/656.
    public var useIntegratedSwiftDriver: Bool = false

    /// A flag that indicates this build should check whether targets only import
    /// their explicitly declared dependencies.
    @Option(help: "Check that targets only import their explicitly declared dependencies.")
    public var explicitTargetDependencyImportCheck: TargetDependencyImportCheckingMode = .none

    /// The build system to use.
    @Option(
        name: .customLong("build-system"),
        help: "Specify the build system to use.",
    )
    var _buildSystemArgument: BuildSystemArgument = .supported(.swiftbuild)

    var _buildSystem: BuildSystemProvider.Kind {
        self._buildSystemArgument.kind ?? .swiftbuild
    }

    /// The Debug Information Format to use.
    @Option(name: .customLong("debug-info-format", withSingleDash: true), help: "The Debug Information Format to use.")
    public var debugInfoFormat: DebugInfoFormat? = nil


    /// Determines whether to build with testability enabled (`-enable-testing`).
    ///
    /// If neither `--enable-testability` nor `--disable-testability` is passed, testability is enabled for
    /// debug builds and disabled for release builds. `swift test` always builds with testability unless
    /// `--disable-testable-imports` is passed.
    @Flag(
        name: .customLong("testability"),
        inversion: .prefixedEnableDisable,
        help: "Determines whether to build with testability enabled. By default, testability is enabled for debug builds and disabled for release builds."
    )
    public var enableTestability: Bool?

    public var buildSystem: BuildSystemProvider.Kind {
        switch self._buildSystem {
        case .swiftbuild:
            return self._buildSystem
        case .native:
            // Multi-arch builds are not supported by `.native`. For backwards compatibility we silently fall back to `.swiftbuild`
            return self.architectures.count > 1 ? .swiftbuild : .native
        }
    }

    /// Whether to enable test discovery on platforms without Objective-C runtime.
    @Flag(help: .hidden)
    public var enableTestDiscovery: Bool = false

    /// The path of the test entry point file to use, instead of synthesizing one or using `XCTMain.swift` in the package (if
    /// present).
    /// This implies `--enable-test-discovery`.
    @Option(
        name: .customLong("experimental-test-entry-point-path"),
        help: .hidden
    )
    public var testEntryPointPath: AbsolutePath?

    /// The LTO mode to use, if any.
    @Option(
        name: .customLong("experimental-lto-mode"),
        help: .hidden
    )
    public var linkTimeOptimizationMode: LinkTimeOptimizationMode?

    @Flag(inversion: .prefixedEnableDisable, help: .hidden)
    public var getTaskAllowEntitlement: Bool? = nil

    // Whether to omit frame pointers
    // this can be removed once the backtracer uses DWARF instead of frame pointers
    @Flag(inversion: .prefixedNo, help: .hidden)
    public var omitFramePointers: Bool? = nil

    // Whether to enable task backtrace logging.
    @Flag(
        name: .customLong("enable-task-backtraces"),
        help: "Log a backtrace explaining why each build task ran. Requires '--verbose', '--very-verbose', or '--trace-events-file'."
    )
    var _enableTaskBacktraces: Bool = false

    @Flag(name: .customLong("experimental-task-backtraces"), help: .hidden)
    var _deprecated_enableTaskBacktraces: Bool = false

    public var enableTaskBacktraces: Bool {
        self._enableTaskBacktraces || self._deprecated_enableTaskBacktraces
    }

    // Path to write a Trace Event Format JSON file with build task timeline data.
    @Option(
        name: .customLong("trace-events-file"),
        help: "Write a Trace Event Format JSON file containing a timeline of build tasks to the given path.",
        completion: .file()
    )
    var _traceEventsFilePath: String? = nil

    @Option(name: .customLong("experimental-trace-events-file"), help: .hidden)
    var _deprecated_traceEventsFilePath: String? = nil

    public var traceEventsFilePath: String? {
        self._traceEventsFilePath ?? self._deprecated_traceEventsFilePath
    }

    // Build dynamic library targets as frameworks (only available for Darwin targets and only when using the 'swiftbuild' build-system (currently used for tests).
    @Flag(name: .customLong("experimental-build-dylibs-as-frameworks"), help: .hidden )
    public var shouldBuildDylibsAsFrameworks: Bool = false

    /// Enable code size profiling by emitting SIL, LLVM IR, and optimization records.
    @Flag(name: .customLong("experimental-enable-codesize-profile"), help: "Generate SIL, LLVM IR, and optimization record files for code size profiling.")
    public var enableCodesizeProfile: Bool = false

    /// The directory for code size profiling output files (SIL, IR, optimization records).
    @Option(name: .customLong("experimental-codesize-profile-output-dir"), help: "Directory to store code size profiling output files.")
    public var codesizeProfileOutputDirectory: String?

    // @Flag works best when there is a default value present
    // if true, false aren't enough and a third state is needed
    // nil should not be the goto. Instead create an enum
    public enum StoreMode: EnumerableFlag {
        case autoIndexStore
        case enableIndexStore
        case disableIndexStore
    }

    public enum TargetDependencyImportCheckingMode: String, Codable, ExpressibleByArgument, CaseIterable {
        case none
        case warn
        case error
    }

    /// See `BuildParameters.LinkTimeOptimizationMode` for details.
    public enum LinkTimeOptimizationMode: String, Codable, ExpressibleByArgument {
        /// See `BuildParameters.LinkTimeOptimizationMode.full` for details.
        case full
        /// See `BuildParameters.LinkTimeOptimizationMode.thin` for details.
        case thin
    }

    /// See `BuildParameters.DebugInfoFormat` for details.
    public enum DebugInfoFormat: String, Codable, ExpressibleByArgument, CaseIterable {
        /// See `BuildParameters.DebugInfoFormat.dwarf` for details.
        case dwarf
        /// See `BuildParameters.DebugInfoFormat.codeview` for details.
        case codeview
        /// See `BuildParameters.DebugInfoFormat.none` for details.
        case none
    }

    @Flag(
        name: .customLong("experimental-strip-products"),
        inversion: .prefixedEnableDisable,
        help: "Whether or not to strip debug symbols from the final binary.",
    )
    public var stripProducts: Bool?

    public func validate() throws {
        if case .removed(let name) = self._buildSystemArgument {
            throw ValidationError(
                "'--build-system \(name)' is no longer supported; use '--build-system \(BuildSystemProvider.Kind.swiftbuild)' instead."
            )
        }
    }

    func emitDeprecationWarnings(to observabilityScope: ObservabilityScope) {
        if self._buildSystem != .swiftbuild {
            observabilityScope.emit(.deprecatedBuildSystem(buildSystem: self._buildSystem))
        }
        if !self._ignoredXcbuildFlags.isEmpty {
            observabilityScope.emit(.ignoredXcbuildFlags)
        }
    }

    enum BuildSystemArgument: ExpressibleByArgument {
        case supported(BuildSystemProvider.Kind)
        case removed(String)

        private static let removedBuildSystems: Set<String> = ["xcode"]

        init?(argument: String) {
            if let kind = BuildSystemProvider.Kind(argument: argument) {
                self = .supported(kind)
            } else if Self.removedBuildSystems.contains(argument) {
                self = .removed(argument)
            } else {
                return nil
            }
        }

        var kind: BuildSystemProvider.Kind? {
            switch self {
            case .supported(let kind): kind
            case .removed: nil
            }
        }

        var defaultValueDescription: String {
            switch self {
            case .supported(let kind): kind.rawValue
            case .removed(let name): name
            }
        }

        static var allValueStrings: [String] {
            BuildSystemProvider.Kind.allValueStrings
        }

        static var allValueDescriptions: [String: String] {
            BuildSystemProvider.Kind.allValueDescriptions
        }

        static var defaultCompletionKind: CompletionKind {
            BuildSystemProvider.Kind.defaultCompletionKind
        }
    }
}

public struct LinkerOptions: ParsableArguments {
    public init() {}

    @Flag(
        name: .customLong("dead-strip"),
        inversion: .prefixedEnableDisable,
        help: "Determines whether the linker strips unused code."
    )
    public var linkerDeadStrip: Bool = true

    /// Disables adding `$ORIGIN/@loader_path` to the `rpath`, which is useful when deploying.
    @Flag(name: .customLong("disable-local-rpath"), help: "Disable adding $ORIGIN/@loader_path to the rpath by default.")
    public var shouldDisableLocalRpath: Bool = false
}

/// Which testing libraries to use (and any related options).
@_spi(SwiftPMInternal)
public struct TestLibraryOptions: ParsableArguments {
    public init() {}

    /// Whether to enable support for XCTest (as explicitly specified by the user).
    ///
    /// Callers generally want to use ``enableXCTestSupport`` because it
    /// has the correct default value if the user doesn't specify one.
    @Flag(name: .customLong("xctest"),
          inversion: .prefixedEnableDisable,
          help: "Determines whether the build includes XCTest support.")
    public var explicitlyEnableXCTestSupport: Bool?

    /// Whether to enable support for Swift Testing (as explicitly specified by the user).
    ///
    /// Callers generally want to use ``enableSwiftTestingLibrarySupport`` because it
    /// has the correct default value if the user doesn't specify one.
    @Flag(name: .customLong("swift-testing"),
          inversion: .prefixedEnableDisable,
          help: "Determines whether the build includes Swift Testing support.")
    public var explicitlyEnableSwiftTestingLibrarySupport: Bool?

    /// The legacy experimental equivalent of ``explicitlyEnableSwiftTestingLibrarySupport``.
    ///
    /// This option will be removed in a future update.
    @Flag(name: .customLong("experimental-swift-testing"),
          inversion: .prefixedEnableDisable,
          help: .private)
    public var explicitlyEnableExperimentalSwiftTestingLibrarySupport: Bool?

    /// The common implementation for `isEnabled()` and `isExplicitlyEnabled()`.
    ///
    /// It's intentional that `isEnabled()` isn't simply this function with a
    /// default value for the `default` argument. There's no "true" default
    /// value to use; it depends on the semantics the caller is interested in.
    private func isEnabled(_ library: TestingLibrary, `default`: Bool, swiftCommandState: SwiftCommandState) -> Bool {
        switch library {
        case .xctest:
            if let explicitlyEnableXCTestSupport {
                return explicitlyEnableXCTestSupport
            }
            if let toolchain = try? swiftCommandState.getHostToolchain(),
               toolchain.swiftSDK.xctestSupport == .supported {
                return `default`
            }
            return false
        case .swiftTesting:
            return explicitlyEnableSwiftTestingLibrarySupport ?? explicitlyEnableExperimentalSwiftTestingLibrarySupport ?? `default`
        }
    }

    /// Test whether or not a given library is enabled.
    public func isEnabled(_ library: TestingLibrary, swiftCommandState: SwiftCommandState) -> Bool {
        isEnabled(library, default: true, swiftCommandState: swiftCommandState)
    }

    /// Test whether or not a given library was explicitly enabled by the developer.
    public func isExplicitlyEnabled(_ library: TestingLibrary, swiftCommandState: SwiftCommandState) -> Bool {
        isEnabled(library, default: false, swiftCommandState: swiftCommandState)
    }
}

public struct TraitOptions: ParsableArguments {
    public init() {}

    /// The traits to enable for the package.
    @Option(
        name: .customLong("traits"),
        help: "Enable the specified traits of the package. Specify multiple traits as a comma-separated list, for example: `--traits Trait1,Trait2`. When enabling specific traits, you must also explicitly enable the default traits by passing `defaults` to this option."
    )
    package var _enabledTraits: String?

    /// The set of enabled traits for the package.
    public var enabledTraits: Set<String>? {
        self._enabledTraits.flatMap { Set($0.components(separatedBy: ",")) }
    }

    /// Enables all traits of the package.
    @Flag(
        name: .customLong("enable-all-traits"),
        help: "Enable all traits of the package."
    )
    public var enableAllTraits: Bool = false

    /// Disables all default traits of the package.
    @Flag(
        name: .customLong("disable-default-traits"),
        help: "Disable all default traits of the package."
    )
    public var disableDefaultTraits: Bool = false
}

extension TraitConfiguration {
    public init(traitOptions: TraitOptions) {
        var enabledTraits = traitOptions.enabledTraits
        if traitOptions.disableDefaultTraits {
            // If there are no enabled traits specified we can disable the
            // default trait by passing in an empty set. Otherwise the enabling specific traits
            // requires the user to pass the default as well.
            enabledTraits = enabledTraits ?? []
        }
        self.init(
            enabledTraits: enabledTraits,
            enableAllTraits: traitOptions.enableAllTraits
        )
    }
}

public struct SBOMOptions: ParsableArguments {
    public init() {}

    /// The SBOM specification(s) to generate.
    @Option(
        name: .customLong("sbom-spec"),
        help: ArgumentHelp("Set the SBOM specification and generate an SBOM.")
    )
    package var _sbomSpecs: [SBOMModel.Spec] = []

    /// The directory path to generate SBOM(s) in.
    @Option(
        name: .customLong("sbom-output-dir"),
        help: ArgumentHelp("The absolute or relative directory path to generate the SBOM(s) in. Must be used with --sbom-spec. (default: <scratch_path>/sboms)."),
        completion: .directory
    )
    package var _sbomDirectory: AbsolutePath?

    /// Filter SBOM components and dependencies by entity.
    @Option(
        name: .customLong("sbom-filter"),
        help: ArgumentHelp("Filter the SBOM components and dependencies by products and/or packages. Must be used with --sbom-spec.")
    )
    package var _sbomFilter: SBOMModel.Filter? = nil

    /// Whether to treat SBOM generation errors as warnings.
    @Flag(
        name: .customLong("sbom-warning-only"),
        help: ArgumentHelp("Treat SBOM generation errors as warnings. Must be used with --sbom-spec. (default: false).")
    )
    package var _sbomWarningOnly: Bool = false

    // MARK: - Computed properties with environment variable support

    /// The SBOM specifications with environment variable fallback. The CLI flag takes precedence.
    /// Throws an error if the environment variable contains an invalid value.
    package var sbomSpecs: [SBOMModel.Spec] {
        get throws {
            if !_sbomSpecs.isEmpty {
                return _sbomSpecs
            }
            if let envSpecs = Basics.ConfigurableEnvVar.SWIFTPM_BUILD_SBOM_SPEC.value(from: Environment.current) {
                let specStrings = envSpecs.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                var specs: Set<SBOMModel.Spec> = []
                for specString in specStrings {
                    guard let spec = SBOMModel.Spec(rawValue: specString) else {
                        throw SBOMModel.SBOMCommandError.invalidSpecValue(value: specString)
                    }
                    specs.insert(spec)
                }
                if !specs.isEmpty {
                    return specs.sorted { $0.rawValue < $1.rawValue }
                }
            }
            return []
        }
    }

    /// The SBOM directory with environment variable fallback. The CLI flag takes precedence.
    package var sbomDirectory: AbsolutePath? {
        if let cmdLineDir = _sbomDirectory {
            return cmdLineDir
        }
        if let envDir = ConfigurableEnvVar.SWIFTPM_BUILD_SBOM_OUTPUT_DIR.value(from: Environment.current) {
            guard let path = AbsolutePath(argument: envDir) else {
                return nil
            }
            return path
        }
        return nil
    }

    /// The SBOM filter with environment variable fallback. The CLI flag takes precedence.
    /// Throws an error if the environment variable contains an invalid value.
    package var sbomFilter: SBOMModel.Filter {
        get throws {
            if let cliFilter = _sbomFilter {
                return cliFilter
            }
            if let envFilter = Basics.ConfigurableEnvVar.SWIFTPM_BUILD_SBOM_FILTER.value(from: Environment.current) {
                guard let filter = SBOMModel.Filter(rawValue: envFilter) else {
                    throw SBOMModel.SBOMCommandError.invalidFilterValue(value: envFilter)
                }
                return filter
            }
            return .all
        }
    }

    /// The SBOM warning-only mode with environment variable fallback. The CLI flag takes precedence.
    package var sbomWarningOnly: Bool {
        if _sbomWarningOnly {
            return true
        }
        if let envWarningOnly = Basics.ConfigurableEnvVar.SWIFTPM_BUILD_SBOM_WARNING_ONLY.value(from: Environment.current) {
            let lowercased = envWarningOnly.lowercased()
            return !["false", "0", "no"].contains(lowercased)
        }
        return false
    }
}

// MARK: - Extensions

extension BuildConfiguration {
    public init?(argument: String) {
        self.init(rawValue: argument)
    }
}

extension AbsolutePath {
    public init?(argument: String) {
        if let cwd = localFileSystem.currentWorkingDirectory {
            guard let path = try? AbsolutePath(validating: argument, relativeTo: cwd) else {
                return nil
            }
            self = path
        } else {
            guard let path = try? AbsolutePath(validating: argument) else {
                return nil
            }
            self = path
        }
    }

    public static var defaultCompletionKind: CompletionKind {
        // This type is most commonly used to select a directory, not a file.
        // Specify '.file()' in an argument declaration when necessary.
        .directory
    }
}

extension WorkspaceConfiguration.CheckingMode {
    public init?(argument: String) {
        self.init(rawValue: argument)
    }
}

extension Sanitizer {
    public init?(argument: String) {
        if let sanitizer = Sanitizer(rawValue: argument) {
            self = sanitizer
            return
        }

        for sanitizer in Sanitizer.allCases where sanitizer.shortName == argument {
            self = sanitizer
            return
        }

        return nil
    }

    /// All the sanitizer options in a comma-separated string
    fileprivate static var formattedValues: String {
        Sanitizer.allCases.map(\.rawValue).joined(separator: ", ")
    }
}

extension PackageIdentity {
    public init?(argument: String) {
        self = .plain(argument)
    }
}

extension URL {
    public init?(argument: String) {
        self.init(string: argument)
    }
}

extension BuildCacheConfiguration.SizeLimit {
    public init?(argument: String) {
        guard let sizeLimit = try? BuildCacheConfiguration.SizeLimit.parse(argument) else {
            return nil
        }
        self = sizeLimit
    }
}

extension BuildConfiguration: ExpressibleByArgument {}
extension AbsolutePath: ExpressibleByArgument {}
extension BuildCacheConfiguration.SizeLimit: ExpressibleByArgument {}
extension WorkspaceConfiguration.CheckingMode: ExpressibleByArgument {}
extension Sanitizer: ExpressibleByArgument {}
extension BuildSystemProvider.Kind: ExpressibleByArgument {}
extension Version: @retroactive ExpressibleByArgument {}
extension PackageIdentity: ExpressibleByArgument {}
extension URL: @retroactive ExpressibleByArgument {}
