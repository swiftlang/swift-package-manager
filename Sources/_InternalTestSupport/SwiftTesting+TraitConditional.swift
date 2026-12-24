//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014 - 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import class Foundation.FileManager
import class Foundation.ProcessInfo
import class PackageLoading.ManifestLoader
import class PackageModel.UserToolchain
import struct PackageModel.ToolsVersion
import DriverSupport
public import Basics
public import Testing
import TSCclibc  // for SPM_posix_spawn_file_actions_addchdir_np_supported

extension Trait where Self == Testing.ConditionTrait {
    /// Skip test if the host operating system does not match the running OS.
    public static func requireHostOS(_ os: OperatingSystem, _ comment: Comment? = nil, when condition: Bool = true) -> Self {
        enabled(comment ?? "This test requires a \(os) host OS.") {
            ProcessInfo.hostOperatingSystem == os && condition
        }
    }

    /// Skip test if the host operating system matches the running OS.
    public static func skipHostOS(_ os: OperatingSystem, because comment: Comment? = nil) -> Self {
        disabled(comment ?? "This test cannot run on a \(os) host OS.") {
            ProcessInfo.hostOperatingSystem == os
        }
    }

    public static func requireCompiledWith6_3OrLater(because comment: Comment? = nil) -> Self {
        enabled(comment ?? "This needs to have been compiled with Swift 6.3 or later.") {
            #if compiler(>=6.3)
            true
            #else
            false
            #endif
        }
    }

    @available(*, deprecated, message: "use `requireCompiledWith6_3OrLater(because:) instead")
    public static func requireCompiledWith6_3OrLater(_ comment: Comment? = nil) -> Self {
        requireCompiledWith6_3OrLater(because: comment)
    }

    /// Enabled only if toolchain support swift concurrency
    public static var requiresSwiftConcurrencySupport: Self {
        enabled("skipping because test environment doesn't support concurrency") {
            (try? UserToolchain.default)?.supportsSwiftConcurrency() != nil
        }
    }

    /// Enabled only if 'llvm-profdata' is available
    public static var requiresLLVMProfData: Self {
        disabled("skipping test because the `llvm-profdata` tool isn't available") {
            try (try? UserToolchain.default)?.getLLVMProf() == nil
        }
    }

    /// Enabled only if 'llvm-cov' is available
    public static var requiresLLVMCov: Self {
        disabled("skipping test because the `llvm-cov` tool isn't available") {
            try (try? UserToolchain.default)?.getLLVMCov() == nil
        }
    }

    /// Enabled only if 'swift-symbolgraph-extract' is available
    public static var requiresSymbolgraphExtract: Self {
        disabled("skipping test because the `swift-symbolgraph-extract` tools isn't available") {
            try (try? UserToolchain.default)?.getSymbolGraphExtract() == nil
        }
    }

    public static var requiresFuzzerSanitizerSupport: Self {
        enabled("skipping because the toolchain does not ship the libFuzzer runtime") {
            (try? UserToolchain.default)?.supportsFuzzerSanitizer() ?? false
        }
    }

    public static var requiresGeneratedHeaderUnderlyingModuleIncludeBase: Self {
        return Self.requiresFrontEndFlags(flags: ["-generated-header-underlying-module-include-base"])
    }

    /// Enabled only if the toolchain's `PackageDescription` library (used to compile manifests)
    /// supports `SwiftSetting.bridgingHeader`. This is probed by actually compiling a minimal
    /// manifest that uses the API, rather than checking a tools-version or OS, because toolchain
    /// snapshots don't reliably indicate whether a specific API has landed yet.
    public static var requiresBridgingHeaderManifestSupport: Self {
        enabled("skipping because the toolchain's PackageDescription library doesn't support `SwiftSetting.bridgingHeader`") {
            try await testWithTemporaryDirectory { tmpDir in
                let manifestPath = tmpDir.appending("Package.swift")
                try localFileSystem.writeFileContents(
                    manifestPath,
                    string: """
                    // swift-tools-version: 6.5
                    import PackageDescription
                    let package = Package(
                        name: "BridgingHeaderProbe",
                        targets: [
                            .target(
                                name: "Probe",
                                swiftSettings: [.bridgingHeader("Probe.h", visibility: .internal)]
                            ),
                        ]
                    )
                    """
                )

                let manifestLoader = ManifestLoader(toolchain: try UserToolchain.default)
                do {
                    _ = try await manifestLoader.load(
                        manifestPath: manifestPath,
                        packageKind: .root(tmpDir),
                        toolsVersion: .v6_5,
                        fileSystem: localFileSystem,
                        observabilityScope: ObservabilitySystem.makeForTesting().topScope
                    )
                    return true
                } catch {
                    return false
                }
            }
        }
    }

    /// Enabled only is stdlib is supported by the toolchain
    public static var requiresStdlibSupport: Self {
        enabled("skipping because static stdlib is not supported by the toolchain") {
            let args = try [
                UserToolchain.default.swiftCompilerPath.pathString,
                "-static-stdlib", "-emit-executable", "-o", "/dev/null", "-",
            ]
            let process = AsyncProcess(arguments: args)
            let stdin = try process.launch()
            stdin.write(sequence: "".utf8)
            try stdin.close()
            let result = try await process.waitUntilExit()

            return result.exitStatus == .terminated(code: 0)
        }
    }

    /// Enabled if toolsupm suported SDK Dependent Tests
    public static var requiresSDKDependentTestsSupport: Self {
        enabled("skipping because test environment doesn't support this test") {
            (try? UserToolchain.default)!.supportsSDKDependentTests()
        }
    }

    // Enabled if the toolchain has supported features
    public static var supportsSupportedFeatures: Self {
        enabled("skipping because test environment compiler doesn't support `-print-supported-features`") {
            (try? UserToolchain.default)!.supportsSupportedFeatures
        }
    }

    /// Skip of the executable is not available
    public static func requires(executable: String) -> Self {
        let message: Comment?
        let isToolAvailable: Bool
        do {
            try _requiresTools(executable)
            isToolAvailable = true
            message = nil
        } catch (let AsyncProcessResult.Error.nonZeroExit(result)) {
            isToolAvailable = false
            message = "Skipping as tool \(executable) is not found in the path. (\(result.description))"
        } catch {
            isToolAvailable = false
            message = "Skipping. Unable to determine if tool exists. Error: \(error) "
        }
        return enabled(if: isToolAvailable, message)
    }

    /// Enaled only if marcros are built as dylibs
    public static var requiresBuildingMacrosAsDylibs: Self {
        enabled("test is only supported if `BUILD_MACROS_AS_DYLIBS` is set") {
            #if BUILD_MACROS_AS_DYLIBS
                true
            #else
                false
            #endif
        }
    }

    /// Check for required compiler support
    public static func requiresFrontEndFlags(flags: Set<String>) -> Self {
        enabled("test requires \(flags.joined(separator: ", "))") {
            try DriverSupport.checkSupportedFrontendFlags(flags: flags, toolchain: UserToolchain.default, fileSystem: localFileSystem)
        }
    }

    private static func requiresHostLibrary(lib: String) -> Self {
        enabled("test requires `\(lib)` to exist in the host toolchain") {
            let libSwiftSyntaxMacrosPath = try UserToolchain.default.hostLibDir.appending("libSwiftSyntaxMacros.dylib")
            return localFileSystem.exists(libSwiftSyntaxMacrosPath)
        }
    }

    public static var requiresSwiftTestingMacros: Self {
        requiresHostLibrary(lib: "libSwiftSyntaxMacros.dylib")
    }

    /// Ensure platform support working directory
    public static var requiresWorkingDirectorySupport: Self {
        enabled("working directory not supported on this platform") {
            #if !os(Windows)
                // needed for archiving
                if SPM_posix_spawn_file_actions_addchdir_np_supported() {
                    return true
                } else {
                    return false
                }
            #else
                return true
            #endif
        }
    }

    /// Skip test unconditionally
    public static func skip(_ comment: Comment? = nil) -> Self {
        disabled(comment ?? "Unconditional skip, a comment should be added for the reason") { true }
    }

    /// Skip test if the environment is self hosted.
    public static func skipSwiftCISelfHosted(_ comment: Comment? = nil) -> Self {
        disabled(comment ?? "SwiftCI is self hosted") {
            ProcessInfo.processInfo.environment["SWIFTCI_IS_SELF_HOSTED"] != nil
        }
    }

    /// Skip test if the test environment has a restricted network access, i.e. cannot get to internet.
    public static func requireUnrestrictedNetworkAccess(_ comment: Comment? = nil) -> Self {
        disabled(comment ?? "CI Environment has restricted network access") {
            ProcessInfo.processInfo.environment["SWIFTCI_RESTRICTED_NETWORK_ACCESS"] != nil
        }
    }

    /// Test required setting ENABLE_TARGET_BASED_DEPENDENCY_RESOLUTION define
    public static var requiresTargetBasedDependencyResolution: Self {
        enabled("enabled as target based dependency resolution is defined") {
            #if ENABLE_TARGET_BASED_DEPENDENCY_RESOLUTION
                true
            #else
                false
            #endif
        }
    }

    public static var requiresStaticLinuxSwiftSDK: Self {
        enabled("Static Linux Swift SDK is not installed") {
            try await findCompilerAndSDKIDForTesting(for: .staticLinux) != nil
        }
    }
    public static var requiresWebAssemblySwiftSDK: Self {
        enabled("WebAssembly Swift SDK is not installed") {
            try await findCompilerAndSDKIDForTesting(for: .webassembly) != nil
        }
    }

    /// Skip test if the  environment does not have the Android NDK setup/installed
    public static var requireAndroidNDK:  Self {
        enabled("Environment does not have an Android NDK configured") {
            ProcessInfo.processInfo.environment["ANDROID_NDK_HOME"] != nil
        }
    }

    /// Skip the test unless the host is macOS and all of the given Apple platform SDKs (by `xcrun` SDK name,
    /// e.g. `xros` or `driverkit`) are installed in the selected Xcode.
    public static func requiresAppleSDKs(_ sdkNames: String...) -> Self {
        enabled("Requires the \(sdkNames.joined(separator: ", ")) SDK(s), which are not installed") {
            #if os(macOS)
            for sdkName in sdkNames {
                let result = try await AsyncProcess.popen(
                    arguments: ["/usr/bin/xcrun", "--sdk", sdkName, "--show-sdk-path"]
                )
                guard case .terminated(code: 0) = result.exitStatus else {
                    return false
                }
            }
            return true
            #else
            return false
            #endif
        }
    }

    // SKip the test if the Android Swift SDK is not installed
    public static var requiresAndroidSwiftSDK: Self {
        enabled("Android Swift SDK is not installed") {
            try await findCompilerAndSDKIDForTesting(for: .android) != nil
        }
    }

    /// Skip test if built by XCode.
    public static func skipIfXcodeBuilt() -> Self {
        disabled("Tests built by Xcode") {
            #if Xcode
                true
            #else
                false
            #endif
        }
    }

    /// Skip test if compiler is older than 6.2.
    public static var requireSwift6_2: Self {
        enabled("This test requires Swift 6.2, or newer.") {
            #if compiler(>=6.2)
                true
            #else
                false
            #endif
        }
    }
    /// Skip test if compiler is older than 6.3.
    public static var requireSwift6_3: Self {
        enabled("This test requires Swift 6.3, or newer.") {
            #if compiler(>=6.3)
                true
            #else
                false
            #endif
        }
    }

    /// Skip test if compiler is older than 6.4.
    public static var requireSwift6_4: Self {
        enabled("This test requires Swift 6.4, or newer.") {
            #if compiler(>=6.4)
                true
            #else
                false
            #endif
        }
    }

    /// Skip test if compiler is older than 6.5.
    public static var requireSwift6_5: Self {
        enabled("This test requires Swift 6.5, or newer.") {
            #if compiler(>=6.5)
                true
            #else
                false
            #endif
        }
    }

}
