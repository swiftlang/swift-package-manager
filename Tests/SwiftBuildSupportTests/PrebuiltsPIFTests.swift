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

import Basics
import Foundation
import PackageLoading
import SwiftBuild
import SPMBuildCore
import SwiftBuildSupport
import Testing
import _InternalTestSupport

@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly) @testable import PackageGraph
@_spi(SwiftPMInternal) @testable import PackageModel

@Suite(
    .disabled(if: PackageModel.Platform.prebuiltsHost == nil, "Prebuilts aren't supported on this host")
)
struct PrebuiltsPIFTests {
    let prebuiltLibrary = PrebuiltLibrary(
        identity: .plain("swift-syntax"),
        libraryName: "MacroSupport",
        path: "/MyPackage/.build/prebuilts/swift-syntax/600.0.1/6.1-MacroSupport-macos_aarch64",
        checkoutPath: "/MyPackage/.build/checkouts/swift-syntax",
        products: [
            "SwiftBasicFormat",
            "SwiftCompilerPlugin",
            "SwiftDiagnostics",
            "SwiftIDEUtils",
            "SwiftOperators",
            "SwiftParser",
            "SwiftParserDiagnostics",
            "SwiftRefactor",
            "SwiftSyntax",
            "SwiftSyntaxBuilder",
            "SwiftSyntaxMacros",
            "SwiftSyntaxMacroExpansion",
            "SwiftSyntaxMacrosTestSupport",
            "SwiftSyntaxMacrosGenericTestSupport",
            "_SwiftCompilerPluginMessageHandling",
            "_SwiftLibraryPluginProvider",
        ],
        includePath: [
            "Sources/_SwiftSyntaxCShims/include"
        ]
    )

    let fs = InMemoryFileSystem(
        emptyFiles: [
            "/MyPackage/Sources/Base/Base.swift",
            "/MyPackage/Sources/Intermediate/Intermediate.swift",
            "/MyPackage/Sources/Macros/Macros.swift",
            "/MyPackage/Sources/MacroLib/MacroLib.swift",
            "/MyPackage/Sources/Generator/Generator.swift",
            "/MyPackage/Plugins/Plugin/Plugin.swift",
            "/MyRoot/Sources/MyApp/MyApp.swift",
            "/swift-syntax/Sources/SwiftSyntaxMacros/SwiftSyntaxMacros.swift",
        ]
    )

    func manifests() throws -> [Manifest] {
        [
            Manifest.createRootManifest(
                displayName: "MyRoot",
                path: "/MyRoot",
                dependencies: [
                    .remoteSourceControl(
                        url: "https://github.com/swiftlang/swift-syntax",
                        requirement: .exact("600.0.1")),
                    .fileSystem(path: "/MyPackage"),
                ],
                products: [
                    try ProductDescription(
                        name: "MyApp",
                        type: .executable,
                        targets: ["MyApp"]
                    )
                ],
                targets: [
                    try TargetDescription(
                        name: "MyApp",
                        dependencies: [
                            .product(name: "MacroLib", package: "MyPackage"),
                            .product(name: "Base", package: "MyPackage"),
                        ],
                        type: .executable
                    )
                ],
            ),
            Manifest.createFileSystemManifest(
                displayName: "MyPackage",
                path: "/MyPackage",
                dependencies: [
                    .remoteSourceControl(
                        url: "https://github.com/swiftlang/swift-syntax",
                        requirement: .exact("600.0.1"))
                ],
                products: [
                    try ProductDescription(
                        name: "MacroLib",
                        type: .library(.automatic),
                        targets: [
                            "MacroLib"
                        ]
                    ),
                    try ProductDescription(
                        name: "Base",
                        type: .library(.automatic),
                        targets: [
                            "Base"
                        ]
                    ),
                ],
                targets: [
                    try TargetDescription(
                        name: "Base",
                        dependencies: [
                            .product(name: "SwiftSyntaxMacros", package: "swift-syntax")
                        ]
                    ),
                    try TargetDescription(
                        name: "Macros",
                        dependencies: [
                            .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                            "Base",
                        ],
                        type: .macro
                    ),
                    try TargetDescription(
                        name: "MacroLib",
                        dependencies: [
                            "Macros"
                        ]
                    ),
                ],
            ),
            Manifest.createRemoteSourceControlManifest(
                displayName: "swift-syntax",
                url: "https://github.com/swiftlang/swift-syntax",
                path: "/swift-syntax",
                products: [
                    try ProductDescription(
                        name: "SwiftSyntaxMacros",
                        type: .library(.automatic),
                        targets: ["SwiftSyntaxMacros"]
                    )
                ],
                targets: [
                    try TargetDescription(name: "SwiftSyntaxMacros")
                ]
            ),
        ]
    }

    @Test func successPath() async throws {
        let observability = ObservabilitySystem.makeForTesting()

        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: manifests(),
            prebuilts: [prebuiltLibrary.identity: [prebuiltLibrary]],
            observabilityScope: observability.topScope
        )

        let pifBuilder: PIFBuilder = PIFBuilder(
            graph: graph,
            parameters: try PIFBuilderParameters.constructDefaultParametersForTesting(
                temporaryDirectory: AbsolutePath.root, addLocalRpaths: .always),
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let (pif, _) = try await pifBuilder.constructPIF(
            buildParameters: mockBuildParameters(destination: .host, buildSystemKind: .swiftbuild)
        )
        #expect(!observability.hasErrorDiagnostics)

        let targetMap = pif.workspace.projects.flatMap(\.underlying.targets).reduce(into: [:]) { $0[$1.common.name] = $1 }

        // Confirm the prebuilt got added
        let targetMacroSupport = try #require(targetMap["MacroSupport"])
        for config in targetMacroSupport.common.buildConfigs {
            let imparted = config.impartedBuildProperties
            let swiftIncludes = try #require(imparted.settings[.SWIFT_INCLUDE_PATHS])
            #expect(swiftIncludes.contains(prebuiltLibrary.path.appending("Modules").pathString))
            let headerSearch = try #require(imparted.settings[.HEADER_SEARCH_PATHS])
            for path in prebuiltLibrary.includePath.map({ prebuiltLibrary.checkoutPath.appending($0) }) {
                #expect(headerSearch.contains(path.pathString))
            }
            let ldflags = try #require(imparted.settings[.OTHER_LDFLAGS])
            #expect(ldflags.contains("-l\(prebuiltLibrary.libraryName)"))
        }

        // Confirm the dependencies are added correctly
        let productMacroSupportId: ProjectModel.GUID = "PACKAGE-PRODUCT:swift-syntax_MacroSupport.MacroSupport"
        let productSwiftSyntaxMacrosId: ProjectModel.GUID = "PACKAGE-PRODUCT:swift-syntax_SwiftSyntaxMacros.SwiftSyntaxMacros"
        for consumer in ["Base", "Macros"] {
            let target = try #require(targetMap[consumer])
            let depMacroSupport = try #require(target.common.dependencies.filter { $0.targetId == productMacroSupportId }.only)
            #expect(depMacroSupport.platformFilters.allSatisfy({ !$0.exclude }))
            let depSwiftSyntaxMacros = try #require(target.common.dependencies.filter { $0.targetId == productSwiftSyntaxMacrosId }.only)
            #expect(depSwiftSyntaxMacros.platformFilters.allSatisfy({ $0.exclude }))
        }
    }

    // Test that having absolute and relative header paths don't overwrite eachother
    @Test func multipleSettings() async throws {
        let observability = ObservabilitySystem.makeForTesting()

        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: manifests(),
            prebuilts: [prebuiltLibrary.identity: [prebuiltLibrary]],
            observabilityScope: observability.topScope
        )

        let macroSupport = try #require(graph.allModules[.init(moduleName: "MacroSupport", packageIdentity: "swift-syntax")])
        macroSupport.underlying.buildSettings.add(.init(values: ["bar"]), for: .SWIFT_INCLUDE_PATHS)
        macroSupport.underlying.buildSettings.add(.init(values: ["foo"]), for: .HEADER_SEARCH_PATHS)

        let pifBuilder: PIFBuilder = PIFBuilder(
            graph: graph,
            parameters: try PIFBuilderParameters.constructDefaultParametersForTesting(
                temporaryDirectory: AbsolutePath.root, addLocalRpaths: .always),
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let (pif, _) = try await pifBuilder.constructPIF(
            buildParameters: mockBuildParameters(destination: .host, buildSystemKind: .swiftbuild)
        )
        #expect(!observability.hasErrorDiagnostics)

        let targetMap = pif.workspace.projects.flatMap(\.underlying.targets).reduce(into: [:]) { $0[$1.common.name] = $1 }
        let targetMacroSupport = try #require(targetMap["MacroSupport"])
        for config in targetMacroSupport.common.buildConfigs {
            let imparted = config.impartedBuildProperties
            // Check that both relative and absolute paths made it
            let swiftIncludes = try #require(imparted.settings[.SWIFT_INCLUDE_PATHS])
            #expect(swiftIncludes.contains(prebuiltLibrary.path.appending("Modules").pathString))
            #expect(swiftIncludes.contains(prebuiltLibrary.path.appending("bar").pathString))
            let headerSearch = try #require(imparted.settings[.HEADER_SEARCH_PATHS])
            for path in prebuiltLibrary.includePath.map({ prebuiltLibrary.checkoutPath.appending($0) }) {
                #expect(headerSearch.contains(path.pathString))
            }
            #expect(headerSearch.contains(prebuiltLibrary.path.appending("foo").pathString))
        }
    }

    @Test func disabledWindowsDifferentArch() async throws {
        let observability = ObservabilitySystem.makeForTesting()

        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: manifests(),
            prebuilts: [prebuiltLibrary.identity: [prebuiltLibrary]],
            observabilityScope: observability.topScope
        )

        struct MockPluginScriptRunner: PluginScriptRunner {
            func compilePluginScript(
                sourceFiles: [AbsolutePath],
                pluginName: String,
                toolsVersion: ToolsVersion,
                workers: UInt32,
                observabilityScope: ObservabilityScope,
                callbackQueue: DispatchQueue,
                delegate: any PluginScriptCompilerDelegate,
                completion: @escaping (Result<PluginCompilationResult, any Error>) -> Void
            ) {
                callbackQueue.sync {
                    completion(.failure(StringError("unimplemented")))
                }
            }

            func buildCommandLine(
                sourceFiles: [AbsolutePath],
                pluginName: String,
                toolsVersion: ToolsVersion,
                workers: UInt32,
                observabilityScope: ObservabilityScope?
            ) -> (commandLine: [String], execName: String, execFilePath: AbsolutePath, diagFilePath: AbsolutePath) {
                fatalError("Not implemented")
            }

            func runPluginScript(
                sourceFiles: [AbsolutePath],
                pluginName: String,
                initialMessage: Data,
                toolsVersion: ToolsVersion,
                workingDirectory: AbsolutePath,
                writableDirectories: [AbsolutePath],
                readOnlyDirectories: [AbsolutePath],
                allowNetworkConnections: [SandboxNetworkPermission],
                workers: UInt32,
                fileSystem: any FileSystem,
                observabilityScope: ObservabilityScope,
                callbackQueue: DispatchQueue,
                delegate: any PluginScriptCompilerDelegate & PluginScriptRunnerDelegate
            ) async throws -> Int32 {
                return 0
            }

            var hostTriple: Triple {
                get throws {
                    return try UserToolchain.default.targetTriple
                }
            }
        }

        let pifBuilder: PIFBuilder = PIFBuilder(
            graph: graph,
            parameters: try PIFBuilderParameters.constructDefaultParametersForTesting(
                temporaryDirectory: AbsolutePath.root,
                addLocalRpaths: .always,
                pluginScriptRunner: MockPluginScriptRunner()
            ),
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let (pif, _) = try await pifBuilder.constructPIF(
            buildParameters: mockBuildParameters(destination: .host, buildSystemKind: .swiftbuild)
        )

        // Set up parameters to mock being on Windows
        // Even thought he arch's are different, both would be detected as host
/*        let (pif, _) = try await pifBuilder.constructPIF(
            buildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .swiftbuild,
                triple: .x86_64Windows
            ),
            hostBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .swiftbuild,
                triple: .arm64Windows
            )
        )
        #expect(!observability.hasErrorDiagnostics)

        // Confirm the prebuilt did not get added
        let targets = pif.workspace.projects.flatMap(\.underlying.targets)
        #expect(!targets.contains(where: { $0.common.name == "MacroSupport" }))
*/    }

}
