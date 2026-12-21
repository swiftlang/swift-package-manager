//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics
public import PackageModel

@_spi(SwiftPMInternal)
public import SPMBuildCore

/// The build parameters that PIF generation depends on.
///
/// PIF generation reads build parameters only through this type, never through `BuildParameters`, so the PIF can't
/// depend on a build parameter without it being listed here. Everything here is also part of the PIF's cache key (see
/// `PIFCacheKey`), so a build whose parameters differ only in ways that don't matter to the PIF, such as verbosity or
/// the number of parallel jobs, reuses the cached PIF.
///
/// Add a parameter here only where the PIF absolutely has to depend on it: each one makes the PIF depend on more of
/// the build's settings, and is a reason to generate it again. Settings that Swift Build can take from the build
/// request instead belong there.
package struct PIFRelevantBuildParameters: Encodable {
    /// The build environment that conditions in the package graph are evaluated in, and that build tool plugins are
    /// invoked for.
    ///
    /// This is what makes the PIF depend on the build configuration.
    package let buildEnvironment: BuildEnvironment

    /// The triple of the build's destination.
    package let triple: Basics.Triple

    /// Whether the build is for the host or for the target.
    package let destination: BuildParameters.Destination

    /// The path of the build's data directory, under which plugin-generated sources are located.
    package let dataPath: AbsolutePath

    /// The warning control flags among the build's Swift compiler flags (see `WarningControlFlags`).
    package let swiftWarningControlFlags: [String]

    /// The path of the Swift compiler, whose directory is a tool search directory for build tool plugins.
    package let swiftCompilerPath: AbsolutePath

    /// The path of the SDK that build tool plugins are given.
    package let sdkRootPath: AbsolutePath?

    /// The paths of the Swift runtime libraries, which commands from build tool plugins are given on platforms other
    /// than macOS.
    package let runtimeLibraryPaths: [AbsolutePath]

    /// The path to the library directory of the active toolchain.
    package let toolchainLibDir: AbsolutePath

    /// Whether the toolchain supports the `-package-name` option.
    package let isPackageAccessModifierSupported: Bool

    /// Whether building for testability is enabled.
    package let enableTestability: Bool

    /// Whether to create dylibs for dynamic library products.
    package let shouldCreateDylibForDynamicProducts: Bool

    /// The paths to search for pkg-config `.pc` files.
    package let pkgConfigDirectories: [AbsolutePath]

    /// Whether to preserve symbolic links in source file paths instead of resolving them to their real path.
    package let shouldPreserveSymlinks: Bool

    /// Whether to leave out rpaths that allow loading libraries adjacent to the current image at runtime.
    package let shouldDisableLocalRpath: Bool

    package init(_ buildParameters: BuildParameters) {
        self.buildEnvironment = buildParameters.buildEnvironment
        self.triple = buildParameters.triple
        self.destination = buildParameters.destination
        self.dataPath = buildParameters.dataPath
        self.swiftWarningControlFlags = WarningControlFlags.extractSwiftWarningControlFlags(
            buildParameters.flags.swiftCompilerFlags.map(\.value)
        )
        self.swiftCompilerPath = buildParameters.toolchain.swiftCompilerPath
        self.sdkRootPath = buildParameters.toolchain.sdkRootPath
        self.runtimeLibraryPaths = buildParameters.toolchain.runtimeLibraryPaths
        self.toolchainLibDir = (try? buildParameters.toolchain.toolchainLibDir) ?? .root
        self.isPackageAccessModifierSupported = buildParameters.driverParameters.isPackageAccessModifierSupported
        self.enableTestability = buildParameters.enableTestability
        self.shouldCreateDylibForDynamicProducts = buildParameters.shouldCreateDylibForDynamicProducts
        self.pkgConfigDirectories = buildParameters.pkgConfigDirectories
        self.shouldPreserveSymlinks = buildParameters.shouldPreserveSymlinks
        self.shouldDisableLocalRpath = buildParameters.linkingParameters.shouldDisableLocalRpath
    }
}
