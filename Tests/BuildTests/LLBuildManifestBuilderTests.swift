//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2015-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//
import Foundation

import Basics
@testable import Build
import LLBuildManifest

@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly)
import PackageGraph

import PackageModel
import struct SPMBuildCore.BuildParameters

import _InternalBuildTestSupport
@_spi(SwiftPMInternal)
import _InternalTestSupport

import Testing

struct LLBuildManifestBuilderTests {
    @Test
    func createProductCommand() async throws {
        let pkg = AbsolutePath("/pkg")
        let fs = InMemoryFileSystem(
            emptyFiles:
                pkg.appending(components: "Sources", "exe", "main.swift").pathString
        )

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: .init(validating: pkg.pathString),
                    targets: [
                        TargetDescription(name: "exe"),
                    ]
                ),
            ],
            observabilityScope: observability.topScope
        )

        // macOS, release build

        var plan = try await mockBuildPlan(
            environment: BuildEnvironment(
                platform: .macOS,
                configuration: .release
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )

        var result = try BuildPlanResult(plan: plan)
        var buildProduct = try result.buildProduct(for: "exe")

        var llbuild = LLBuildManifestBuilder(
            plan,
            fileSystem: localFileSystem,
            observabilityScope: observability.topScope
        )
        try llbuild.createProductCommand(buildProduct)

        var basicReleaseCommandNames = [
            AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/release/exe.product/Objects.LinkFileList").pathString,
            "<exe-\(plan.destinationBuildParameters.triple)-release.exe>",
            "C.exe-\(plan.destinationBuildParameters.triple)-release.exe",
        ]

        #expect(llbuild.manifest.commands.map(\.key).sorted() == basicReleaseCommandNames.sorted())

        // macOS, debug build

        plan = try await mockBuildPlan(
            environment: BuildEnvironment(
                platform: .macOS,
                configuration: .debug
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )

        result = try BuildPlanResult(plan: plan)
        buildProduct = try result.buildProduct(for: "exe")

        llbuild = LLBuildManifestBuilder(plan, fileSystem: fs, observabilityScope: observability.topScope)
        try llbuild.createProductCommand(buildProduct)

        let entitlementsCommandName = "C.exe-\(plan.destinationBuildParameters.triple)-debug.exe-entitlements"
        var basicDebugCommandNames = [
            AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/exe.product/Objects.LinkFileList").pathString,
            "<exe-\(plan.destinationBuildParameters.triple)-debug.exe>",
            "C.exe-\(plan.destinationBuildParameters.triple)-debug.exe",
        ]

        #expect(llbuild.manifest.commands.map(\.key).sorted() == (basicDebugCommandNames + [
            AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/exe-entitlement.plist").pathString,
            entitlementsCommandName,
        ]).sorted())

        let entitlementsCommand = try #require(
            llbuild.manifest.commands[entitlementsCommandName]?.tool as? ShellTool,
            "unexpected entitlements command type"
        )

        #expect(entitlementsCommand.inputs == [
            .file("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/exe", isMutated: true),
            .file("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/exe-entitlement.plist"),
        ])
        #expect(entitlementsCommand.outputs == [
            .virtual("exe-\(plan.destinationBuildParameters.triple)-debug.exe-CodeSigning"),
        ])

        // Linux, release build

        plan = try await mockBuildPlan(
            environment: BuildEnvironment(
                platform: .linux,
                configuration: .release
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )

        result = try BuildPlanResult(plan: plan)
        buildProduct = try result.buildProduct(for: "exe")

        llbuild = LLBuildManifestBuilder(plan, fileSystem: localFileSystem, observabilityScope: observability.topScope)
        try llbuild.createProductCommand(buildProduct)

        basicReleaseCommandNames = [
            AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/release/exe.product/Objects.LinkFileList").pathString,
            "<exe-\(plan.destinationBuildParameters.triple)-release.exe>",
            "C.exe-\(plan.destinationBuildParameters.triple)-release.exe",
        ]

        #expect(llbuild.manifest.commands.map(\.key).sorted() == basicReleaseCommandNames.sorted())

        // Linux, debug build

        plan = try await mockBuildPlan(
            environment: BuildEnvironment(
                platform: .linux,
                configuration: .debug
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )

        result = try BuildPlanResult(plan: plan)
        buildProduct = try result.buildProduct(for: "exe")

        llbuild = LLBuildManifestBuilder(plan, fileSystem: fs, observabilityScope: observability.topScope)
        try llbuild.createProductCommand(buildProduct)

        basicDebugCommandNames = [
            AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/exe.product/Objects.LinkFileList").pathString,
            "<exe-\(plan.destinationBuildParameters.triple)-debug.exe>",
            "C.exe-\(plan.destinationBuildParameters.triple)-debug.exe",
        ]

        #expect(llbuild.manifest.commands.map(\.key).sorted() == basicDebugCommandNames.sorted())
    }

    /// Verifies that two modules with the same name but different triples don't share same build manifest keys.
    @Test
    func toolsBuildTriple() async throws {
        let (graph, fs, scope) = try macrosPackageGraph()
        let productsTriple = Triple.x86_64MacOS
        let toolsTriple = Triple.arm64Linux

        let plan = try await BuildPlan(
            destinationBuildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true,
                triple: productsTriple
            ),
            toolsBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .native,
                triple: toolsTriple
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: scope
        )

        let builder = LLBuildManifestBuilder(plan, fileSystem: fs, observabilityScope: scope)
        let manifest = try builder.generateManifest(at: "/manifest")

        #expect(manifest.commands["C.SwiftSyntax-aarch64-unknown-linux-gnu-debug-tool.module"] != nil)
        // Ensure that Objects.LinkFileList is -tool suffixed.
        #expect(manifest.commands[AbsolutePath("/path/to/build/aarch64-unknown-linux-gnu/debug/MMIOMacros-tool.product/Objects.LinkFileList").pathString] != nil)
    }

    /// Verifies that llbuild writes the output file map from the manifest, and that the Swift compile command
    /// depends on it.
    @Test
    func outputFileMapIsManifestNode() async throws {
        let fs = InMemoryFileSystem(emptyFiles: ["/Pkg/Sources/Lib/A.swift", "/Pkg/Sources/Lib/B.swift"])
        let observability = ObservabilitySystem.makeForTesting()
        let (plan, description) = try await outputFileMapTestPlan(fileSystem: fs, observability: observability)
        let outputFileMapPath = description.tempsPath.appending("output-file-map.json")

        let builder = LLBuildManifestBuilder(plan, fileSystem: fs, observabilityScope: observability.topScope)
        let manifest = try builder.generateManifest(at: "/manifest")

        #expect(WriteAuxiliary.fileTypes.contains { $0.name == WriteAuxiliary.OutputFileMap.name })
        let writeCommand = try #require(manifest.commands[outputFileMapPath.pathString]?.tool as? WriteAuxiliaryFile)
        let contents = try WriteAuxiliary.OutputFileMap.getFileContents(inputs: writeCommand.inputs)
        for source in description.sources {
            #expect(contents.contains("\"\(source._nativePathString(escaped: true))\""))
        }
        // A missing map is also created during planning, with the same contents, and computed only once.
        #expect(try fs.readFileContents(outputFileMapPath) == contents)
        #expect(observability.diagnostics.filter { $0.message.hasPrefix("Writing SIL files to:") }.count == 1)

        let compileCommand = try #require(manifest.commands[description.getCommandName()])
        #expect(compileCommand.tool.inputs.contains(.file(outputFileMapPath)))
    }

    /// Verifies that planning does not replace an existing output file map. Otherwise every replanning would
    /// trigger a recompilation, and another planning run could replace the map llbuild wrote for this build.
    @Test
    func existingOutputFileMapIsNotReplacedDuringPlanning() async throws {
        let fs = InMemoryFileSystem(emptyFiles: ["/Pkg/Sources/Lib/A.swift", "/Pkg/Sources/Lib/B.swift"])
        let observability = ObservabilitySystem.makeForTesting()
        let (plan, description) = try await outputFileMapTestPlan(fileSystem: fs, observability: observability)
        let outputFileMapPath = description.tempsPath.appending("output-file-map.json")
        let staleContents = "{}\n"
        try fs.createDirectory(outputFileMapPath.parentDirectory, recursive: true)
        try fs.writeFileContents(outputFileMapPath, string: staleContents)

        let builder = LLBuildManifestBuilder(plan, fileSystem: fs, observabilityScope: observability.topScope)
        let manifest = try builder.generateManifest(at: "/manifest")

        #expect(try fs.readFileContents(outputFileMapPath) == staleContents)
        let writeCommand = try #require(manifest.commands[outputFileMapPath.pathString]?.tool as? WriteAuxiliaryFile)
        #expect(try WriteAuxiliary.OutputFileMap.getFileContents(inputs: writeCommand.inputs) != staleContents)
    }

    private func outputFileMapTestPlan(
        fileSystem fs: InMemoryFileSystem,
        observability: TestingObservability
    ) async throws -> (BuildPlan, SwiftModuleBuildDescription) {
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    targets: [
                        TargetDescription(name: "Lib")
                    ]
                )
            ],
            observabilityScope: observability.topScope
        )
        #expect(observability.diagnostics.isEmpty)

        var destinationParameters = mockBuildParameters(destination: .target, buildSystemKind: .native)
        destinationParameters.driverParameters.emitSILFiles = true
        let plan = try await BuildPlan(
            destinationBuildParameters: destinationParameters,
            toolsBuildParameters: mockBuildParameters(destination: .host, buildSystemKind: .native),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let description = try BuildPlanResult(plan: plan).moduleBuildDescription(for: "Lib").swift()
        return (plan, description)
    }

    /// Verifies the DLLs in an artifact bundle are copied to the output directory on Windows only
    @Test func windowsDLLsInArtifactBundle() async throws {
        let fs = InMemoryFileSystem(
            emptyFiles: [
                "/MyPkg/Sources/MyExe/MyExe.swift"
            ]
        )

        try fs.writeFileContents("/MyPkg/my.artifactbundle/info.json", string: """
            {
              "schemaVersion": "1.0",
              "artifacts": {
                "MyBinaryLib": {
                  "version": "1",
                  "type": "staticLibrary",
                  "variants": [
                    {
                      "path": "x86_64-unknown-windows-msvc/MyBinaryLib.lib",
                      "staticLibraryMetadata": {
                        "headerPaths": [
                          "include"
                        ]
                      },
                      "supportedTriples": [
                        "x86_64-unknown-windows-msvc"
                      ]
                    },
                    {
                      "path": "arm64-apple-macosx/libMyBinaryLib.a",
                      "staticLibraryMetadata": {
                        "headerPaths": [
                          "include"
                        ]
                      },
                      "supportedTriples": [
                        "arm64-apple-macosx"
                      ]
                    },
                  ]
                },
                "MyBinaryLib.DLL": {
                  "type": "experimentalWindowsDLL",
                  "version": "1.0.0",
                  "variants": [
                    {
                      "path": "x86_64-unknown-windows-msvc/MyBinaryLib.dll",
                      "supportedTriples": [
                        "x86_64-unknown-windows-msvc"
                      ]
                    }
                  ]
                }
              }
            }
            """)

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                .createRootManifest(
                    displayName: "MyPkg",
                    path: "/MyPkg",
                    products: [
                        .init(name: "MyExe", type: .executable, targets: ["MyExe"])
                    ],
                    targets: [
                        .init(name: "MyBinaryLib", path: "dist", type: .binary),
                        .init(name: "MyExe", dependencies: ["MyBinaryLib"], type: .executable),
                    ]
                )
            ],
            binaryArtifacts: [
                .plain("MyPkg"): [
                    "MyBinaryLib": .init(
                        kind: .artifactsArchive(types: [
                            .staticLibrary,
                            .executable,
                        ]),
                        originURL: nil, path: "/MyPkg/my.artifactbundle")
                ]
            ],
            observabilityScope: observability.topScope
        )
        #expect(!observability.hasErrorDiagnostics)

        let windowsPlan = try await mockBuildPlan(
            triple: .x86_64Windows,
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        #expect(!observability.hasErrorDiagnostics)

        let windowsBuild = LLBuildManifestBuilder(windowsPlan, fileSystem: fs, observabilityScope: observability.topScope)
        #expect(!observability.hasErrorDiagnostics)
        let windowsManifest = try windowsBuild.generateManifest(at: "/windows.manifest")

        let windowsLink = try #require(windowsManifest.commands["C.MyExe-x86_64-unknown-windows-msvc-debug.exe"])
        let windowsLinkTool = try #require(windowsLink.tool as? ShellTool)
        #expect(windowsLinkTool.arguments.contains("-lMyBinaryLib"))

        let dll: AbsolutePath = "/path/to/build/x86_64-unknown-windows-msvc/debug/MyBinaryLib.dll"
        let windowsDLLCopy = try #require(windowsManifest.commands[dll.pathString])
        let windowsDLLCopyTool = try #require(windowsDLLCopy.tool as? CopyTool)
        let windowsDLLOutput: Node = .file("/path/to/build/x86_64-unknown-windows-msvc/debug/MyBinaryLib.dll")
        #expect(
            windowsDLLCopyTool.inputs == [.file("/MyPkg/my.artifactbundle/x86_64-unknown-windows-msvc/MyBinaryLib.dll")]
            && windowsDLLCopyTool.outputs == [windowsDLLOutput]
        )

        // Make sure the copy command is consumed in the build graph
        let consumerCommand = try #require(windowsManifest.commands.filter({ $0.value.tool.inputs.contains(windowsDLLOutput) }).only)
        #expect(consumerCommand.key == "C.MyExe-x86_64-unknown-windows-msvc-debug.module")

        let macosPlan = try await mockBuildPlan(
            triple: .arm64MacOS,
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        #expect(!observability.hasErrorDiagnostics)

        let macosBuild = LLBuildManifestBuilder(macosPlan, fileSystem: fs, observabilityScope: observability.topScope)
        #expect(!observability.hasErrorDiagnostics)
        let macosManifest = try macosBuild.generateManifest(at: "/macos.manifest")

        let macosLink = try #require(macosManifest.commands["C.MyExe-arm64-apple-macosx-debug.exe"])
        let macosLinkTool = try #require(macosLink.tool as? ShellTool)
        #expect(macosLinkTool.arguments.contains("-lMyBinaryLib"))

        #expect(!macosManifest.commands.contains(where: {
            $0.value.tool.inputs.contains(.file("/MyPkg/my.artifactbundle/x86_64-unknown-windows-msvc/MyBinaryLib.dll"))
        }))
    }
}
