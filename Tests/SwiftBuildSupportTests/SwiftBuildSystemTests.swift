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

import Testing

@testable import SwiftBuildSupport
import SPMBuildCore

import var TSCBasic.stderrStream
import Basics
import Workspace
import PackageModel
import PackageGraph
import PackageLoading

@testable import SwiftBuild
import SWBBuildService

import _InternalTestSupport

func withInstantiatedSwiftBuildSystem(
    fromFixture fixtureName: String,
    buildParameters: BuildParameters? = nil,
    createREPLProduct: Bool = false,
    logLevel: Basics.Diagnostic.Severity = .warning,
    do doIt: @escaping (SwiftBuildSupport.SwiftBuildSystem, SWBBuildService, SWBBuildServiceSession, TestingObservability, BuildParameters,) async throws -> (),
) async throws {
    let fileSystem = Basics.localFileSystem

    try await fixture(name: fixtureName) { fixturePath  in
        try await withTemporaryDirectory  { tmpDir in
            let toolchain = try UserToolchain.default
            let buildParameters = if let buildParameters {
                buildParameters
            } else {
                mockBuildParameters(
                    destination: .host,
                    buildPath: tmpDir.appending("build"),
                    toolchain: toolchain,
                    buildSystemKind: .swiftbuild,
                )
            }
            let observabilitySystem: TestingObservability = ObservabilitySystem.makeForTesting()
            var workspaceConfiguration = WorkspaceConfiguration.default
            workspaceConfiguration.createREPLProduct = createREPLProduct
            let workspace = try Workspace(
                fileSystem: fileSystem,
                forRootPackage: fixturePath,
                configuration: workspaceConfiguration,
                customManifestLoader: ManifestLoader(toolchain: toolchain),
            )
            let rootInput = PackageGraphRootInput(packages: [fixturePath], dependencies: [])
            let graphLoader = {
                try await workspace.loadPackageGraph(
                    rootInput: rootInput,
                    observabilityScope: observabilitySystem.topScope
                )
            }

            let pluginScriptRunner = try DefaultPluginScriptRunner(
                fileSystem: fileSystem,
                cacheDir: tmpDir.appending("plugin-script-cache"),
                toolchain: UserToolchain.default,
            )

            let swBuild = try SwiftBuildSystem(
                buildParameters: buildParameters,
                hostBuildParameters: buildParameters,
                packageGraphLoader: graphLoader,
                packageManagerResourcesDirectory: nil,
                additionalFileRules: [],
                outputStream: TSCBasic.stderrStream,
                logLevel: logLevel,
                fileSystem: fileSystem,
                observabilityScope: observabilitySystem.topScope,
                pluginConfiguration: PluginConfiguration(
                    scriptRunner: pluginScriptRunner,
                    workDirectory: tmpDir.appending("plugin-script-working-dir"),
                    disableSandbox: true,
                ),
                delegate: nil,
                scratchDirectory: tmpDir.appending("scratchDirectory"),
                shouldDisableSandbox: false,
            )

            try await SwiftBuildSupport.withService(
                connectionMode: .inProcessStatic(swiftbuildServiceEntryPoint),
            ) { service in

                let result = await service.createSession(
                    name: "session",
                    cachePath: nil,
                    inferiorProductsPath: nil,
                    environment: nil,
                )

                let buildSession: SWBBuildServiceSession
                switch result {
                case (.success(let session), _):
                    buildSession = session
                case (.failure(let error), _):
                    throw StringError("\(error)")
                    // throw SessionFailedError(error: error, diagnostics: diagnostics)
                }

                do {
                    try await doIt(swBuild, service, buildSession, observabilitySystem, buildParameters)
                    try await buildSession.close()
                } catch {
                    try await buildSession.close()
                    throw error
                }
            }
        }
    }
}

extension PackageModel.Sanitizer {
    var hasSwiftBuildSupport: Bool {
        switch self {
            case .address, .thread, .undefined, .scudo, .fuzzer: true
        }
    }

    var swiftBuildSettingName: String? {
        switch self {
            case .address: "ENABLE_ADDRESS_SANITIZER"
            case .thread: "ENABLE_THREAD_SANITIZER"
            case .undefined: "ENABLE_UNDEFINED_BEHAVIOR_SANITIZER"
            case .scudo: "ENABLE_SCUDO_SANITIZER"
            case .fuzzer: "ENABLE_LIBFUZZER"
        }

    }
}

@Suite(
    .tags(
        .TestSize.medium,
    ),
    .requireCompiledWith6_3OrLater(because: "https://github.com/swiftlang/swift-corelibs-foundation/pull/5269")
)
struct SwiftBuildSystemTests {

    @Test
    func replIncludesGeneratedModuleMaps() async throws {
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "CFamilyTargets/ModuleMapGenerationCases",
            createREPLProduct: true,
        ) { swiftBuild, _, _, _, _ in
            let result = try await swiftBuild.build(
                subset: .allExcludingTests,
                buildOutputs: [.replArguments],
            )
            let replArguments = try #require(result.replArguments)

            #expect(replArguments.contains("-Xcc"))
            #expect(!replArguments.contains("-fmodule-map-file="))
            let moduleMapPathRegex = try! Regex(#"-fmodule-map-file=.*(/|\\)FlatInclude.modulemap"#)
            #expect(
                replArguments.contains {
                    $0.contains(moduleMapPathRegex)
                },
                "replArguments does not contain expected arguments.  REPL arguments: \(replArguments)",
            )
        }
    }

    @Suite(
        .tags(
            .FunctionalArea.Sanitizer,
        )
    )
    struct SanitizerTests {

        @Test(
            arguments: PackageModel.Sanitizer.allCases.filter { $0.hasSwiftBuildSupport },
        )
        func sanitizersSettingSetCorrectBuildRequest(
            sanitizer: Sanitizer,
        ) async throws {
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    sanitizers: [sanitizer],
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings: SWBBuildParameters = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)

                let swbSettingName = try #require(sanitizer.swiftBuildSettingName)
                #expect(synthesizedArgs.table[swbSettingName] == "YES")
            }

        }

        @Test(
            arguments: PackageModel.Sanitizer.allCases.filter { !$0.hasSwiftBuildSupport },
        )
        func unsupportedSanitizersRaisesError(
            sanitizer: Sanitizer,
        ) async throws {
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    sanitizers: [sanitizer],
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                await #expect(throws: (any Error).self) {
                    try await swiftBuild.makeBuildParameters(
                        service: service,
                        session: session,
                        symbolGraphOptions: nil,
                        setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                        shouldDisableSandbox: false,
                    )
                }
            }
        }
    }

    @Test
    func userSwiftExecOverrideIsAlwaysHonoured() async throws {
        let base = try UserToolchain.default
        let overrideCompiler = base.swiftCompilerPath.parentDirectory.appending(executableName("swift"))
        var environment = Environment.current
        environment["SWIFT_EXEC"] = overrideCompiler.pathString
        let overridden = try UserToolchain(swiftSDK: base.swiftSDK, environment: environment)
        try #require(overridden.swiftCompilerPath == overrideCompiler)
        try #require(overrideCompiler != base.swiftCompilerPath)

        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .host,
                toolchain: overridden,
                buildSystemKind: .swiftbuild,
            ),
        ) { swiftBuild, service, session, _, _ in
            let buildSettings: SWBBuildParameters = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                shouldDisableSandbox: false,
            )

            let synthesized = try #require(buildSettings.overrides.synthesized)
            #expect(synthesized.table["SWIFT_EXEC"] == overrideCompiler.pathStringWithPosixSlashes)
        }
    }

    @Test(
        arguments: [
            (architectures: ["arm64"], expected: "YES" as String?),
            (architectures: ["arm64", "x86_64"], expected: "YES" as String?),
            (architectures: [String](), expected: nil as String?),
        ]
    )
    func moduleOnlyArchsDisabledWhenArchitecturesAreRequested(
        architectures: [String],
        expected: String?,
    ) async throws {
        var buildParameters = mockBuildParameters(
            destination: .host,
            toolchain: try UserToolchain.default,
            buildSystemKind: .swiftbuild,
        )
        buildParameters.architectures = architectures.isEmpty ? nil : architectures

        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: buildParameters,
        ) { swiftBuild, service, session, _, _ in
            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false,
                shouldDisableSandbox: false,
            )

            let synthesized = try #require(buildSettings.overrides.synthesized)
            #expect(synthesized.table["SWIFT_DISABLE_MODULE_ONLY_ARCHS"] == expected)
        }
    }

    @Suite(
        .tags(
            .FunctionalArea.LinkSwiftStaticStdlib,
        ),
    )
    struct SwiftStaticStdlibSettingTests {
        @Test
        func makingBuildParametersRaisesAWarningWhenRunOnDarwin() async throws {
            // GIVEN we have a Darwin triple
            let triple = try Triple("x86_64-apple-macosx")
            // AND we want to statically link Swift sdtlib
            let shouldLinkStaticSwiftStdlib = true
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    shouldLinkStaticSwiftStdlib: shouldLinkStaticSwiftStdlib,
                    triple: triple,
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                // WHEN we make the build parameter
                let _: SWBBuildParameters = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                    shouldDisableSandbox: false,
                )

                // THEN we expect a warning to be emitted
                let warnings = observabilityScope.diagnostics.filter {
                    $0.severity == .warning
                }
                #expect(warnings.count == 1)

                let diagnostic = try #require(warnings.first)
                // AND we expect the diagnostic message, severity and description to be as expected
                #expect(diagnostic.message == Basics.Diagnostic.swiftBackDeployWarning.message)
                #expect(diagnostic.severity == Basics.Diagnostic.swiftBackDeployWarning.severity)
                #expect(diagnostic.description == Basics.Diagnostic.swiftBackDeployWarning.description)
            }
        }

        @Test(
            arguments: [
                (shouldLinkStaticSwiftStdlib: true, expectedValue: "YES"),
                (shouldLinkStaticSwiftStdlib: false, expectedValue: "NO"),
            ]
        )
        func swiftStaticStdLibSettingIsSetCorrectly(
            shouldLinkStaticSwiftStdlib: Bool,
            expectedValue: String
        ) async throws {
            // GIVEN we have a non-darwin triple AND we want statically link Swift sdtlib or not
            let nonDarwinTriple = try Triple("i686-pc-windows-cygnus")
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    shouldLinkStaticSwiftStdlib: shouldLinkStaticSwiftStdlib,
                    triple: nonDarwinTriple,
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                // WHEN we make the build parameter
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                    shouldDisableSandbox: false,
                )

                // THEN we don't expect any warnings to be emitted
                let warnings = observabilityScope.diagnostics.filter {
                    $0.severity == .warning
                }
                #expect(warnings.isEmpty)

                // AND we expect the build setting to be set correctly
                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
                #expect(synthesizedArgs.table["SWIFT_FORCE_STATIC_LINK_STDLIB"] == expectedValue)
            }
        }
    }

    @Test(
        arguments: BuildParameters.IndexStoreMode.allCases,
    )
    func indexModeSettingSetCorrectBuildRequest(
        indexStoreSettingUT: BuildParameters.IndexStoreMode
    ) async throws {
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .host,
                toolchain: try UserToolchain.default,
                buildSystemKind: .swiftbuild,
                indexStoreMode: indexStoreSettingUT,
            ),
        ) { swiftBuild, service, session, observabilityScope, buildParameters in
            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                shouldDisableSandbox: false,
            )

            let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
            let expectedSettingValue: String? = switch indexStoreSettingUT {
                case .on: "YES"
                case .off: "NO"
                case .auto: nil
            }
            let expectedPathValue: AbsolutePath? = switch indexStoreSettingUT {
                case .on, .auto: try await swiftBuild.indexStore(for: buildParameters)
                case .off: nil
            }
            let expectedCompilerIndexStoreValue: String? = switch indexStoreSettingUT {
                case .on: "YES"
                case .off, .auto: nil
            }

            #expect(synthesizedArgs.table["SWIFT_INDEX_STORE_ENABLE"] == expectedSettingValue)
            #expect(synthesizedArgs.table["CLANG_INDEX_STORE_ENABLE"] == expectedSettingValue)
            #expect(synthesizedArgs.table["COMPILER_INDEX_STORE_ENABLE"] == expectedCompilerIndexStoreValue)
            if let expectedPathValue {
                let swiftPath = try #require(
                    synthesizedArgs.table["SWIFT_INDEX_STORE_PATH"],
                    "SWIFT_INDEX_STORE_PATH is not set",
                )
                let clangPath = try #require(
                    synthesizedArgs.table["CLANG_INDEX_STORE_PATH"],
                    "CLANG_INDEX_STORE_PATH is not set",
                )
                #expect(AbsolutePath(swiftPath) == expectedPathValue)
                #expect(AbsolutePath(clangPath) == expectedPathValue)
            } else {
                #expect(synthesizedArgs.table["SWIFT_INDEX_STORE_PATH"] == nil)
                #expect(synthesizedArgs.table["CLANG_INDEX_STORE_PATH"] == nil)
            }

            let buildRequest = try await swiftBuild.makeBuildRequest(
                service: service,
                session: session,
                configuredTargets: [],
                derivedDataPath: buildParameters.dataPath,
                symbolGraphOptions: nil,
                setToolchainSetting: false,
                shouldDisableSandbox: false,
            )
            let arenaInfo = try #require(buildRequest.parameters.arenaInfo)
            #expect(arenaInfo.indexEnableDataStore == (indexStoreSettingUT != .off))
            // `indexDataStoreFolderPath` is populated via `AbsolutePath.pathStringWithPosixSlashes`,
            // SwiftBuild's `Path` wire format, which always uses `/` regardless of host OS.
            #expect(arenaInfo.indexDataStoreFolderPath == expectedPathValue?.pathStringWithPosixSlashes)
        }
    }


    @Test(
        arguments: [
            (stripProductsSettingUT: true, expectedValue: "YES"),
            (stripProductsSettingUT: false, expectedValue: "NO"),
            (stripProductsSettingUT: nil, expectedValue: "NO"),
        ]
    )
    func validatestripProductsetting(
        stripProductsSettingUT: Bool?,
        expectedValue: String
    ) async throws {
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .host,
                toolchain: try UserToolchain.default,
                buildSystemKind: .swiftbuild,
                stripProducts: stripProductsSettingUT,
            ),
        ) { swiftBuild, service, session, observabilityScope, buildParameters in

            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                shouldDisableSandbox: false,
            )

            let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
            let actual = synthesizedArgs.table["STRIP_INSTALLED_PRODUCT"]
            #expect(
                actual == expectedValue,
                "strip install products: \(String(describing: stripProductsSettingUT)) >>> Actual: '\(actual)' expected: '\(expectedValue)'",
            )
       }
    }

    @Test(
        .serialized,
        arguments: [
            (linkerDeadStripUT: true, expectedValue: "YES"),
            (linkerDeadStripUT: false, expectedValue: nil),
        ]
    )
    func validateDeadStripSetting(
        linkerDeadStripUT: Bool,
        expectedValue: String?
    ) async throws {
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .host,
                toolchain: try UserToolchain.default,
                buildSystemKind: .swiftbuild,
                linkerDeadStrip: linkerDeadStripUT,
            ),
        ) { swiftBuild, service, session, observabilityScope, buildParameters in

            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false, // Set this to false as SwiftBuild checks the toolchain path
                shouldDisableSandbox: false,
            )

            let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
            let actual = synthesizedArgs.table["DEAD_CODE_STRIPPING"]
            #expect(
                actual == expectedValue,
                "dead strip: \(linkerDeadStripUT) >>> Actual: '\(actual)' expected: '\(String(describing: expectedValue))'",
            )
       }
    }


    @Test(
        .issue("https://github.com/swiftlang/swift-package-manager/issues/9321", relationship: .verifies),
        arguments: [
            0,
            1,
            2,
            10,
        ],
    )
    func numberOfWorkersBuildParameterSetsTheExpectedSwiftBuildRequest(
        expectedNumberOfWorkers: UInt32,
    ) async throws {
        try await withTemporaryDirectory { tempDir in
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    numberOfWorkers: expectedNumberOfWorkers,
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildRequest = try await swiftBuild.makeBuildRequest(
                    service: service,
                    session: session,
                    configuredTargets: [],
                    derivedDataPath: tempDir,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                #expect(buildRequest.schedulerLaneWidthOverride == expectedNumberOfWorkers)
            }
        }
    }

    @Test
    func bareMetalTripleOverridesAreDestinationOnly() async throws {
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .target,
                toolchain: try UserToolchain.default,
                buildSystemKind: .swiftbuild,
                triple: try Triple("armv7em-none-none-eabi")
            )
        ) { swiftBuild, service, session, _, _ in
            let parameters = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false,
                shouldDisableSandbox: false
            )
            let settings = try #require(parameters.overrides.synthesized).table

            // The same build request also builds host tools, which must keep their host triple.
            for (key, value) in [
                "ARCHS": "armv7em",
                "VALID_ARCHS": "armv7em",
                "LLVM_TARGET_TRIPLE_VENDOR": "none",
                "LLVM_TARGET_TRIPLE_SUFFIX": "-eabi",
            ] {
                #expect(settings[key] == nil, "Bare-metal overrides must not apply to host tools")
                #expect(settings["\(key)[__destination_platform=YES]"] == value)
            }
        }
    }

    @Test
    func cFlagsAppliedToSwiftInBuildRequest() async throws {
        try await withTemporaryDirectory { tempDir in
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    flags: .init(cCompilerFlags: [BuildFlag(value: "-DFoo", source: .commandLineOptions)]),
                    buildSystemKind: .swiftbuild
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildRequest = try await swiftBuild.makeBuildRequest(
                    service: service,
                    session: session,
                    configuredTargets: [],
                    derivedDataPath: tempDir,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                #expect(buildRequest.parameters.overrides.synthesized?.table["OTHER_CFLAGS"]?.contains("-DFoo") == true)
                #expect(buildRequest.parameters.overrides.synthesized?.table["OTHER_SWIFT_FLAGS"]?.contains("-Xcc -DFoo") == true)
            }
        }
    }

    @Test
    func moduleCachePathCLIOverride() async throws {
        try await withTemporaryDirectory { tempDir in
            let moduleCachePath = tempDir.appending("shared-module-cache").pathString
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    flags: .init(swiftCompilerFlags: [
                        BuildFlag(value: "-module-cache-path", source: .commandLineOptions),
                        BuildFlag(value: moduleCachePath, source: .commandLineOptions),
                        BuildFlag(value: "-DFoo", source: .commandLineOptions),
                    ]),
                    buildSystemKind: .swiftbuild
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildRequest = try await swiftBuild.makeBuildRequest(
                    service: service,
                    session: session,
                    configuredTargets: [],
                    derivedDataPath: tempDir,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let overrides = buildRequest.parameters.overrides.synthesized?.table
                #expect(overrides?["MODULE_CACHE_DIR"] == moduleCachePath)
                #expect(overrides?["INDEX_MODULE_CACHE_DIR"] == moduleCachePath)
                let otherSwiftFlags = try #require(overrides?["OTHER_SWIFT_FLAGS"])
                #expect(!otherSwiftFlags.contains("-module-cache-path"))
                #expect(otherSwiftFlags.contains("-DFoo"))
            }
        }
    }

    @Suite
    struct DebuggingSettingsTests {

        private static let isMacOS: Bool = {
            #if os(macOS)
            return true
            #else
            return false
            #endif
        }()

        @Test(
            .disabled(if: !Self.isMacOS, "shouldEnableDebuggingEntitlement is only effective on macOS"),
            arguments: [true, false]
        )
        func shouldEnableDebuggingEntitlementSetsDeploymentPostprocessing(
            shouldEnableDebuggingEntitlement: Bool
        ) async throws {
            // Note: shouldEnableDebuggingEntitlement is only effective on macOS
            // (see BuildParameters.Debugging.init where it checks triple.isMacOSX)
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    triple: .x86_64MacOS,
                    shouldEnableDebuggingEntitlement: shouldEnableDebuggingEntitlement
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)

                if shouldEnableDebuggingEntitlement {
                    #expect(synthesizedArgs.table["DEPLOYMENT_POSTPROCESSING"] == "NO")
                } else {
                    #expect(synthesizedArgs.table["DEPLOYMENT_POSTPROCESSING"] == nil)
                }
            }
        }

        @Test(
            arguments: [
                (debugInfoFormat: BuildParameters.DebugInfoFormat.dwarf, expectedSetting: "DEBUG_INFORMATION_FORMAT", expectedValue: "dwarf"),
                (debugInfoFormat: BuildParameters.DebugInfoFormat.none, expectedSetting: "GCC_GENERATE_DEBUGGING_SYMBOLS", expectedValue: "NO"),
            ]
        )
        func debugInfoFormatSetsCorrectBuildSettings(
            debugInfoFormat: BuildParameters.DebugInfoFormat,
            expectedSetting: String,
            expectedValue: String
        ) async throws {
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    debugInfoFormat: debugInfoFormat
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
                #expect(synthesizedArgs.table[expectedSetting] == expectedValue)
            }
        }

        @Test
        func debugInfoFormatCodeViewOnWindows() async throws {
            // Test CodeView format separately as it's only supported on Windows
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    triple: .windows,
                    debugInfoFormat: .codeview
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
                #expect(synthesizedArgs.table["DEBUG_INFORMATION_FORMAT"] == "codeview")
            }
        }

        @Test(
            arguments: [
                (omitFramePointers: true, expectedValue: "YES"),
                (omitFramePointers: false, expectedValue: "NO"),
            ]
        )
        func omitFramePointersSetsCorrectBuildSettings(
            omitFramePointers: Bool,
            expectedValue: String
        ) async throws {
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    omitFramePointers: omitFramePointers
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
                #expect(synthesizedArgs.table["CLANG_OMIT_FRAME_POINTERS"] == expectedValue)
                #expect(synthesizedArgs.table["SWIFT_OMIT_FRAME_POINTERS"] == expectedValue)
            }
        }

        @Test
        func omitFramePointersNilDoesNotSetBuildSettings() async throws {
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    omitFramePointers: nil
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)

                // Note: On Linux, omitFramePointers=nil is converted to false by BuildParameters.Debugging.init
                // to preserve frame pointers for better backtraces (see BuildParameters+Debugging.swift:34-36)
                #if os(Linux)
                #expect(synthesizedArgs.table["CLANG_OMIT_FRAME_POINTERS"] == "NO")
                #expect(synthesizedArgs.table["SWIFT_OMIT_FRAME_POINTERS"] == "NO")
                #else
                #expect(synthesizedArgs.table["CLANG_OMIT_FRAME_POINTERS"] == nil)
                #expect(synthesizedArgs.table["SWIFT_OMIT_FRAME_POINTERS"] == nil)
                #endif
            }
        }

        @Test
        func allDebuggingSettingsCombinedWork() async throws {
            // Test that all debugging settings work together correctly
            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    buildSystemKind: .swiftbuild,
                    debugInfoFormat: .dwarf,
                    shouldEnableDebuggingEntitlement: true,
                    omitFramePointers: false
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)

                // Check all settings are present
                #if os(macOS)
                #expect(synthesizedArgs.table["DEPLOYMENT_POSTPROCESSING"] == "NO")
                #endif
                #expect(synthesizedArgs.table["DEBUG_INFORMATION_FORMAT"] == "dwarf")
                #expect(synthesizedArgs.table["CLANG_OMIT_FRAME_POINTERS"] == "NO")
                #expect(synthesizedArgs.table["SWIFT_OMIT_FRAME_POINTERS"] == "NO")
            }
        }

        @Test
        func debuggingFlagsAreFilteredFromCompilerFlags() async throws {
            // Verify that flags with source: .debugging are properly filtered out by rawFlagsForSwiftBuild
            // and don't appear in OTHER_CFLAGS, OTHER_CPLUSPLUSFLAGS, OTHER_SWIFT_FLAGS, or OTHER_LDFLAGS

            let debuggingCFlags = [
                BuildFlag(value: "-g", source: .debugging),
                BuildFlag(value: "-fomit-frame-pointer", source: .debugging)
            ]
            let debuggingSwiftFlags = [
                BuildFlag(value: "-g", source: .debugging),
                BuildFlag(value: "-Xcc", source: .debugging),
                BuildFlag(value: "-fno-omit-frame-pointer", source: .debugging)
            ]
            let userCFlags = [
                BuildFlag(value: "-DUSER_DEFINE", source: .commandLineOptions)
            ]
            let userSwiftFlags = [
                BuildFlag(value: "-DSWIFT_USER", source: .commandLineOptions)
            ]

            let flags = BuildFlags(
                cCompilerFlags: debuggingCFlags + userCFlags,
                cxxCompilerFlags: debuggingCFlags,
                swiftCompilerFlags: debuggingSwiftFlags + userSwiftFlags,
                linkerFlags: []
            )

            try await withInstantiatedSwiftBuildSystem(
                fromFixture: "PIFBuilder/Simple",
                buildParameters: mockBuildParameters(
                    destination: .host,
                    toolchain: try UserToolchain.default,
                    flags: flags,
                    buildSystemKind: .swiftbuild,
                    debugInfoFormat: .dwarf,
                    omitFramePointers: false
                ),
            ) { swiftBuild, service, session, observabilityScope, buildParameters in
                let buildSettings = try await swiftBuild.makeBuildParameters(
                    service: service,
                    session: session,
                    symbolGraphOptions: nil,
                    setToolchainSetting: false,
                    shouldDisableSandbox: false,
                )

                let synthesizedArgs = try #require(buildSettings.overrides.synthesized)

                // Check OTHER_CFLAGS
                let otherCFlags = synthesizedArgs.table["OTHER_CFLAGS"] ?? ""
                #expect(
                    !otherCFlags.contains("-g"),
                    "OTHER_CFLAGS should not contain debug flags with source: .debugging"
                )
                #expect(
                    !otherCFlags.contains("-fomit-frame-pointer"),
                    "OTHER_CFLAGS should not contain frame pointer flags with source: .debugging"
                )
                #expect(
                    otherCFlags.contains("-DUSER_DEFINE"),
                    "OTHER_CFLAGS should contain user flags with source: .commandLineOptions"
                )

                // Check OTHER_CPLUSPLUSFLAGS
                let otherCPlusPlusFlags = synthesizedArgs.table["OTHER_CPLUSPLUSFLAGS"] ?? ""
                #expect(
                    !otherCPlusPlusFlags.contains("-g"),
                    "OTHER_CPLUSPLUSFLAGS should not contain debug flags with source: .debugging"
                )
                #expect(
                    !otherCPlusPlusFlags.contains("-fomit-frame-pointer"),
                    "OTHER_CPLUSPLUSFLAGS should not contain frame pointer flags with source: .debugging"
                )

                // Check OTHER_SWIFT_FLAGS
                let otherSwiftFlags = synthesizedArgs.table["OTHER_SWIFT_FLAGS"] ?? ""
                #expect(
                    !otherSwiftFlags.contains("-g"),
                    "OTHER_SWIFT_FLAGS should not contain debug flags with source: .debugging"
                )
                #expect(
                    !otherSwiftFlags.contains("-fno-omit-frame-pointer"),
                    "OTHER_SWIFT_FLAGS should not contain frame pointer flags with source: .debugging"
                )
                #expect(
                    otherSwiftFlags.contains("-DSWIFT_USER"),
                    "OTHER_SWIFT_FLAGS should contain user flags with source: .commandLineOptions"
                )

                // Verify that dedicated build settings are still set correctly
                #expect(synthesizedArgs.table["DEBUG_INFORMATION_FORMAT"] == "dwarf")
                #expect(synthesizedArgs.table["CLANG_OMIT_FRAME_POINTERS"] == "NO")
                #expect(synthesizedArgs.table["SWIFT_OMIT_FRAME_POINTERS"] == "NO")
            }
        }
    }

    @Test
    func swiftCompilerFlagsForwardedToLinkerDriver() async throws {
        let flags = BuildFlags(
            swiftCompilerFlags: [
                BuildFlag(value: "-no-toolchain-stdlib-rpath", source: .commandLineOptions)
            ]
        )

        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .host,
                toolchain: try UserToolchain.default,
                flags: flags,
                buildSystemKind: .swiftbuild,
            ),
        ) { swiftBuild, service, session, observabilityScope, buildParameters in
            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false,
                shouldDisableSandbox: false,
            )

            let synthesizedArgs = try #require(buildSettings.overrides.synthesized)
            let otherSwiftFlags = try #require(synthesizedArgs.table["OTHER_SWIFT_FLAGS"])
            #expect(otherSwiftFlags.contains("-no-toolchain-stdlib-rpath"))
            let ldFlagsSwiftc = try #require(synthesizedArgs.table["OTHER_LDFLAGS_SWIFTC_LINKER_DRIVER_swiftc"])
            #expect(ldFlagsSwiftc.contains("-no-toolchain-stdlib-rpath"))
            let otherLDFlags = try #require(synthesizedArgs.table["OTHER_LDFLAGS"])
            #expect(otherLDFlags.contains("$(OTHER_LDFLAGS_SWIFTC_LINKER_DRIVER_$(LINKER_DRIVER))"))
        }
    }

    @Test
    func sdkRootOverrideIsSetInRunDestination() async throws {
        let sdkRoot = AbsolutePath("/fake/sdk/root")
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .host,
                toolchain: try UserToolchain.default,
                buildSystemKind: .swiftbuild,
                sdkRootOverride: sdkRoot,
            ),
        ) { swiftBuild, service, session, observabilityScope, buildParameters in
            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false,
                shouldDisableSandbox: false,
            )

            let runDestination = try #require(buildSettings.activeRunDestination)
            #expect(runDestination.sdk == sdkRoot.pathString)
        }
    }

    @Test
    func sdkRootOverrideIsIgnoredForBareMetalRunDestination() async throws {
        let sdkRoot = AbsolutePath("/fake/sdk/root")
        let triple = try Triple("armv7em-none-none-eabi")
        try await withInstantiatedSwiftBuildSystem(
            fromFixture: "PIFBuilder/Simple",
            buildParameters: mockBuildParameters(
                destination: .target,
                toolchain: try UserToolchain.default,
                buildSystemKind: .swiftbuild,
                triple: triple,
                sdkRootOverride: sdkRoot,
            ),
        ) { swiftBuild, service, session, observabilityScope, buildParameters in
            let buildSettings = try await swiftBuild.makeBuildParameters(
                service: service,
                session: session,
                symbolGraphOptions: nil,
                setToolchainSetting: false,
                shouldDisableSandbox: false,
            )

            let runDestination = try #require(buildSettings.activeRunDestination)
            let buildTargetInfo = try await session.buildTargetInfo(triple: triple.tripleString)
            #expect(runDestination.sdk == buildTargetInfo.sdkName)
        }
    }

    @Test
    func hostSubsetUsesHostBuildParameters() async throws {
        let fileSystem = Basics.localFileSystem
        try await fixture(name: "PIFBuilder/Simple") { fixturePath in
            try await withTemporaryDirectory { tmpDir in
                let hostToolchain = try UserToolchain.default
                let hostParameters = mockBuildParameters(
                    destination: .host,
                    buildPath: tmpDir.appending("build"),
                    toolchain: hostToolchain,
                    buildSystemKind: .swiftbuild,
                )
                let destinationParameters = mockBuildParameters(
                    destination: .target,
                    buildPath: tmpDir.appending("build"),
                    toolchain: hostToolchain,
                    buildSystemKind: .swiftbuild,
                    triple: try Triple("aarch64-unknown-linux-gnu"),
                )
                let observabilitySystem = ObservabilitySystem.makeForTesting()
                let workspace = try Workspace(
                    fileSystem: fileSystem,
                    forRootPackage: fixturePath,
                    customManifestLoader: ManifestLoader(toolchain: hostToolchain),
                )
                let rootInput = PackageGraphRootInput(packages: [fixturePath], dependencies: [])
                let pluginScriptRunner = try DefaultPluginScriptRunner(
                    fileSystem: fileSystem,
                    cacheDir: tmpDir.appending("plugin-script-cache"),
                    toolchain: hostToolchain,
                )
                let swBuild = try SwiftBuildSystem(
                    buildParameters: destinationParameters,
                    hostBuildParameters: hostParameters,
                    packageGraphLoader: {
                        try await workspace.loadPackageGraph(
                            rootInput: rootInput,
                            observabilityScope: observabilitySystem.topScope
                        )
                    },
                    packageManagerResourcesDirectory: nil,
                    additionalFileRules: [],
                    outputStream: TSCBasic.stderrStream,
                    logLevel: .warning,
                    fileSystem: fileSystem,
                    observabilityScope: observabilitySystem.topScope,
                    pluginConfiguration: PluginConfiguration(
                        scriptRunner: pluginScriptRunner,
                        workDirectory: tmpDir.appending("plugin-script-working-dir"),
                        disableSandbox: true,
                    ),
                    delegate: nil,
                    scratchDirectory: tmpDir.appending("scratch"),
                    shouldDisableSandbox: true,
                )

                #expect(swBuild.buildParameters(for: .product("Foo", for: .host)).triple == hostParameters.triple)
                #expect(swBuild.buildParameters(for: .target("Foo", for: .host)).triple == hostParameters.triple)
                #expect(swBuild.buildParameters(for: .product("Foo", for: .target)).triple == destinationParameters.triple)
                #expect(swBuild.buildParameters(for: .product("Foo")).triple == destinationParameters.triple)
                #expect(swBuild.buildParameters(for: .allExcludingTests).triple == destinationParameters.triple)

                try await withService(connectionMode: .inProcessStatic(swiftbuildServiceEntryPoint)) { service in
                    try await withSession(
                        service: service,
                        name: "test-host-subset",
                        toolchain: hostToolchain,
                        packageManagerResourcesDirectory: nil,
                    ) { session, _ in
                        let buildSettings = try await swBuild.makeBuildParameters(
                            service: service,
                            session: session,
                            symbolGraphOptions: nil,
                            setToolchainSetting: false,
                            shouldDisableSandbox: false,
                            buildParameters: swBuild.buildParameters(for: .product("Foo", for: .host)),
                        )
                        let runDestination = try #require(buildSettings.activeRunDestination)
                        let hostTargetInfo = try await session.buildTargetInfo(triple: hostParameters.triple.tripleString)
                        #expect(runDestination.targetArchitecture == hostParameters.triple.archName)
                        #expect(runDestination.platform == hostTargetInfo.platformName)
                    }
                }
            }
        }
    }

    @Suite
    struct AdHocEntitlementsTests {
        private static let getTaskAllowKey = "com.apple.security.get-task-allow"
        private static let applicationIdentifierKeys = [
            "com.apple.application-identifier",
            "application-identifier",
        ]

        @Test
        func macOSSignatureAppliesOnlyGetTaskAllow() throws {
            let (signed, simulated) = SwiftBuildSystemPlanningOperationDelegate.adHocSignedEntitlements(
                sdkRoot: "macosx.sdk",
                entitlementsDestination: "Signature",
                shouldEnableDebuggingEntitlement: true
            )

            #expect(signed == [Self.getTaskAllowKey: .plBool(true)])
            #expect(simulated.isEmpty)
            for key in Self.applicationIdentifierKeys {
                #expect(signed[key] == nil, "ad-hoc signature must not inject \(key)")
            }
        }

        @Test
        func macOSWithoutDebuggingEntitlementSignsNothing() throws {
            let (signed, simulated) = SwiftBuildSystemPlanningOperationDelegate.adHocSignedEntitlements(
                sdkRoot: "macosx.sdk",
                entitlementsDestination: "Signature",
                shouldEnableDebuggingEntitlement: false
            )

            #expect(signed.isEmpty)
            #expect(simulated.isEmpty)
        }

        @Test
        func simulatorAppliesGetTaskAllowToSimulatedEntitlements() throws {
            let (signed, simulated) = SwiftBuildSystemPlanningOperationDelegate.adHocSignedEntitlements(
                sdkRoot: "iphonesimulator.sdk",
                entitlementsDestination: "__entitlements",
                shouldEnableDebuggingEntitlement: true
            )

            #expect(signed.isEmpty)
            #expect(simulated == [Self.getTaskAllowKey: .plBool(true)])
            for key in Self.applicationIdentifierKeys {
                #expect(simulated[key] == nil, "ad-hoc simulated entitlements must not inject \(key)")
            }
        }

        @Test
        func nonDarwinUsesUnprefixedGetTaskAllowKey() throws {
            let (signed, _) = SwiftBuildSystemPlanningOperationDelegate.adHocSignedEntitlements(
                sdkRoot: "linux",
                entitlementsDestination: "Signature",
                shouldEnableDebuggingEntitlement: true
            )

            #expect(signed == ["get-task-allow": .plBool(true)])
        }
    }
}


@Suite(
    .tags(
        .TestSize.small,
    ),
)
struct BuildCacheSettingsTests {
    @Test
    func emptyConfigurationProducesNoSettings() {
        #expect(BuildCacheConfiguration.none.constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false).isEmpty)
    }

    @Test
    func enablingCachingAlsoEnablesExplicitModulesAndPrefixMapping() {
        let result = BuildCacheConfiguration(enabled: true)
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false)
        #expect(result["SWIFT_ENABLE_COMPILE_CACHE"] == "YES")
        #expect(result["CLANG_ENABLE_COMPILE_CACHE"] == "YES")
        // Build caching requires explicit modules, so they are turned on implicitly.
        #expect(result["SWIFT_ENABLE_EXPLICIT_MODULES"] == "YES")
        #expect(result["CLANG_ENABLE_EXPLICIT_MODULES"] == "YES")
        // With no explicit preference, prefix mapping follows the caching state.
        #expect(result["CLANG_ENABLE_PREFIX_MAPPING"] == "YES")
        #expect(result["SWIFT_ENABLE_PREFIX_MAPPING"] == "YES")
        #expect(result["CLANG_ENABLE_PROJECT_PREFIX_MAPPING"] == "YES")
        #expect(result["SWIFT_ENABLE_PROJECT_PREFIX_MAPPING"] == "YES")
        // No plugin path and not an Xcode developer directory, so the plugin isn't enabled.
        #expect(result["COMPILATION_CACHE_ENABLE_PLUGIN"] == nil)
    }

    @Test
    func disablingCachingSetsNoOverrides() throws {
        let result = BuildCacheConfiguration(
            enabled: false,
            casPath: try AbsolutePath(validating: "/tmp/cache"),
            sizeLimit: .size("10G"),
            enableDiagnosticRemarks: true,
            enablePrefixMapping: true
        ).constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: true)
        #expect(result.isEmpty)
    }

    @Test(arguments: [true, false])
    func explicitPrefixMappingOverridesCachingDefault(prefixMapping: Bool) {
        let expected = prefixMapping ? "YES" : "NO"
        let result = BuildCacheConfiguration(enabled: true, enablePrefixMapping: prefixMapping)
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false)
        #expect(result["CLANG_ENABLE_PREFIX_MAPPING"] == expected)
        #expect(result["SWIFT_ENABLE_PREFIX_MAPPING"] == expected)
        #expect(result["CLANG_ENABLE_PROJECT_PREFIX_MAPPING"] == expected)
        #expect(result["SWIFT_ENABLE_PROJECT_PREFIX_MAPPING"] == expected)
    }

    @Test
    func absoluteSizeLimitMapsToLimitSize() {
        let result = BuildCacheConfiguration(enabled: true, sizeLimit: .size("10G"))
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false)
        #expect(result["COMPILATION_CACHE_LIMIT_SIZE"] == "10G")
        #expect(result["COMPILATION_CACHE_LIMIT_PERCENT"] == nil)
    }

    @Test
    func percentSizeLimitMapsToLimitPercent() {
        let result = BuildCacheConfiguration(enabled: true, sizeLimit: .percent(50))
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false)
        #expect(result["COMPILATION_CACHE_LIMIT_PERCENT"] == "50")
        #expect(result["COMPILATION_CACHE_LIMIT_SIZE"] == nil)
    }

    @Test(arguments: [true, false])
    func diagnosticRemarksMapToSetting(diagnosticRemarks: Bool) {
        let result = BuildCacheConfiguration(enabled: true, enableDiagnosticRemarks: diagnosticRemarks)
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false)
        #expect(result["COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS"] == (diagnosticRemarks ? "YES" : "NO"))
    }

    @Test
    func pluginPathEnablesPlugin() throws {
        let result = BuildCacheConfiguration(enabled: true, pluginPath: try AbsolutePath(validating: "/tmp/plugin"))
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: false)
        #expect(result["COMPILATION_CACHE_PLUGIN_PATH"] == "/tmp/plugin")
        #expect(result["COMPILATION_CACHE_ENABLE_PLUGIN"] == "YES")
    }

    @Test
    func xcodeDeveloperDirectoryEnablesPlugin() {
        let result = BuildCacheConfiguration(enabled: true)
            .constructBuildCacheSettingsOverrides(usingXcodeDeveloperDirectory: true)
        #expect(result["COMPILATION_CACHE_ENABLE_PLUGIN"] == "YES")
        #expect(result["COMPILATION_CACHE_PLUGIN_PATH"] == nil)
    }
}
