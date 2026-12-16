//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics

import struct PackageGraph.ModulesGraph
import struct PackageGraph.ResolvedModule
import struct PackageGraph.ResolvedProduct
public import PackageModel
public import SPMBuildCore
import TSCUtility

public struct MockToolchain: PackageModel.Toolchain {
    public let metalToolchainId: String?
    public let metalToolchainPath: Basics.AbsolutePath?
    #if os(Windows)
    public let librarianPath = AbsolutePath("/fake/path/to/link.exe")
    #elseif canImport(Darwin)
    public let librarianPath = AbsolutePath("/fake/path/to/libtool")
    #else
    public let librarianPath = AbsolutePath("/fake/path/to/llvm-ar")
    #endif
    public let swiftCompilerPath: AbsolutePath
    public let includeSearchPaths = [AbsolutePath]()
    public let librarySearchPaths = [AbsolutePath]()
    public let runtimeLibraryPaths: [AbsolutePath] = [AbsolutePath]()
    public let swiftResourcesPath: AbsolutePath?
    public let swiftStaticResourcesPath: AbsolutePath? = nil
    public let sdkRootPath: AbsolutePath? = nil
    public let extraFlags = PackageModel.BuildFlags()
    public let installedSwiftPMConfiguration = InstalledSwiftPMConfiguration.default
    public let swiftPMLibrariesLocation = ToolchainConfiguration.SwiftPMLibrariesLocation(
        manifestLibraryPath: AbsolutePath("/fake/manifestLib/path"), pluginLibraryPath: AbsolutePath("/fake/pluginLibrary/path")
    )
    public var swiftSDK: PackageModel.SwiftSDK
    public let targetTriple = Basics.Triple.macOS
    public let swiftCompilerEnvironment: Basics.Environment = .mockEnvironment
    public let swiftCompilerFlags: [String] = []
    public let swiftCompilerPathForManifests = AbsolutePath("/fake/path/to/manifest/swiftc")

    public func getClangCompiler() throws -> AbsolutePath {
        "/fake/path/to/clang"
    }

    public func _isClangCompilerVendorApple() throws -> Bool? {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    public init(
        swiftResourcesPath: AbsolutePath? = nil,
        swiftCompilerPath: AbsolutePath = AbsolutePath("/fake/path/to/swiftc")
    ) throws {
        self.swiftResourcesPath = swiftResourcesPath
        self.swiftCompilerPath = swiftCompilerPath
        self.metalToolchainPath = nil
        self.metalToolchainId = nil
        self.swiftSDK = try .hostSwiftSDK()
    }
}

extension Basics.Triple {
    public static let x86_64MacOS = try! Self("x86_64-apple-macosx")
    public static let x86_64Linux = try! Self("x86_64-unknown-linux-gnu")
    public static let arm64Linux = try! Self("aarch64-unknown-linux-gnu")
    public static let arm64Android = try! Self("aarch64-unknown-linux-android")
    public static let windows = try! Self("x86_64-unknown-windows-msvc")
    public static let x86_64Windows = try! Self("x86_64-unknown-windows-msvc")
    public static let arm64Windows = try! Self("aarch64-unknown-windows-msvc")
    public static let wasi = try! Self("wasm32-unknown-wasi")
    public static let arm64iOS = try! Self("arm64-apple-ios")
    public static let arm64MacOS = try! Self("arm64-apple-macosx")
}

public let hostTriple = try! UserToolchain.default.targetTriple
#if os(macOS)
public let defaultTargetTriple: String = hostTriple.tripleString(forPlatformVersion: "12.0")
#else
public let defaultTargetTriple: String = hostTriple.tripleString
#endif

public func mockBuildParameters(
    destination: BuildParameters.Destination,
    buildPath: AbsolutePath? = nil,
    config: BuildConfiguration = .debug,
    toolchain: PackageModel.Toolchain = try! MockToolchain(),
    flags: PackageModel.BuildFlags = PackageModel.BuildFlags(),
    buildSystemKind: BuildSystemProvider.Kind,
    shouldLinkStaticSwiftStdlib: Bool = false,
    shouldDisableLocalRpath: Bool = false,
    canRenameEntrypointFunctionName: Bool = false,
    triple: Basics.Triple = hostTriple,
    sdkRootOverride: AbsolutePath? = nil,
    indexStoreMode: BuildParameters.IndexStoreMode = .auto,
    linkerDeadStrip: Bool = true,
    linkTimeOptimizationMode: BuildParameters.LinkTimeOptimizationMode? = nil,
    debugInfoFormat: BuildParameters.DebugInfoFormat = .dwarf,
    shouldEnableDebuggingEntitlement: Bool? = nil,
    omitFramePointers: Bool? = nil,
    enableXCFrameworksOnLinux: Bool = false,
    prepareForIndexing: BuildParameters.PrepareForIndexingMode = .off,
    sanitizers: [Sanitizer] = [],
    numberOfWorkers: UInt32 = 3,
    stripProducts: Bool? = nil,
) -> BuildParameters {
    try! BuildParameters(
        destination: destination,
        dataPath: buildPath ?? AbsolutePath("/path/to/build").appending(triple.tripleString),
        configuration: config,
        toolchain: toolchain,
        triple: triple,
        sdkRootOverride: sdkRootOverride,
        flags: flags,
        buildSystemKind: buildSystemKind,
        pkgConfigDirectories: [],
        workers: numberOfWorkers,
        sanitizers: EnabledSanitizers(Set(sanitizers)),
        indexStoreMode: indexStoreMode,
        prepareForIndexing: prepareForIndexing,
        enableXCFrameworksOnLinux: enableXCFrameworksOnLinux,
        debuggingParameters: .init(
            debugInfoFormat: debugInfoFormat,
            triple: triple,
            shouldEnableDebuggingEntitlement: shouldEnableDebuggingEntitlement ?? (config == .debug),
            omitFramePointers: omitFramePointers
        ),
        driverParameters: .init(
            canRenameEntrypointFunctionName: canRenameEntrypointFunctionName,
        ),
        linkingParameters: .init(
            linkerDeadStrip: linkerDeadStrip,
            linkTimeOptimizationMode: linkTimeOptimizationMode,
            shouldDisableLocalRpath: shouldDisableLocalRpath,
            shouldLinkStaticSwiftStdlib: shouldLinkStaticSwiftStdlib
        ),
        stripProducts: stripProducts,
    )
}

public func mockBuildParameters(
    destination: BuildParameters.Destination,
    environment: BuildEnvironment,
    buildSystem: BuildSystemProvider.Kind,
) -> BuildParameters {
    let triple: Basics.Triple
    switch environment.platform {
    case .macOS:
        triple = Triple.x86_64MacOS
    case .linux:
        triple = Triple.arm64Linux
    case .android:
        triple = Triple.arm64Android
    case .windows:
        triple = Triple.windows
    default:
        fatalError("unsupported platform in tests")
    }

    return mockBuildParameters(
        destination: destination,
        config: environment.configuration ?? .debug,
        buildSystemKind: buildSystem,
        triple: triple,
    )
}
