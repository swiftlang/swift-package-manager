//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2023-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import Build

@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly)
import PackageGraph

import PackageModel
@testable import SourceKitLSPAPI
import SPMBuildCore
import _InternalTestSupport
import XCTest

final class SourceKitLSPAPITests: XCTestCase {
    private func pluginConfiguration(fileSystem: InMemoryFileSystem) throws -> PluginConfiguration {
        return PluginConfiguration(
            scriptRunner: DefaultPluginScriptRunner(
                fileSystem: fileSystem,
                cacheDir: "/tmp/cache",
                toolchain: try MockToolchain()
            ),
            workDirectory: "/tmp/cache",
            disableSandbox: false
        )
    }

    func testBasicSwiftPackage() async throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Pkg/Sources/exe/main.swift",
            "/Pkg/Sources/exe/README.md",
            "/Pkg/Sources/exe/exe.docc/GettingStarted.md",
            "/Pkg/Sources/exe/Resources/some_file.txt",
            "/Pkg/Sources/lib/lib.swift",
            "/Pkg/Sources/lib/README.md",
            "/Pkg/Sources/lib/lib.docc/GettingStarted.md",
            "/Pkg/Sources/lib/Resources/some_file.txt",
            "/Pkg/Plugins/plugin/plugin.swift"
        )

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    toolsVersion: .v5_10,
                    targets: [
                        TargetDescription(
                            name: "exe",
                            dependencies: ["lib"],
                            resources: [.init(rule: .copy, path: "Resources/some_file.txt")],
                            type: .executable
                        ),
                        TargetDescription(
                            name: "lib",
                            dependencies: [],
                            resources: [.init(rule: .copy, path: "Resources/some_file.txt")]
                        ),
                        TargetDescription(name: "plugin", type: .plugin, pluginCapability: .buildTool)
                    ]),
            ],
            observabilityScope: observability.topScope
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let plan = try await BuildPlan(
            destinationBuildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            toolsBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let description = BuildDescription(buildPlan: plan, pluginConfiguration: try pluginConfiguration(fileSystem: fs))

        try description.checkArguments(
            for: "exe",
            graph: graph,
            partialArguments: [
                "-module-name", "exe",
                "-package-name", "pkg",
                "-emit-dependencies",
                "-emit-module",
                "-emit-module-path", AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/Modules/exe.swiftmodule").pathString
            ],
            resources: [.init(filePath: "/Pkg/Sources/exe/Resources/some_file.txt")],
            ignoredFiles: [.init(filePath: "/Pkg/Sources/exe/exe.docc")],
            otherFiles: [.init(filePath: "/Pkg/Sources/exe/README.md")],
            isPartOfRootPackage: true
        )
        try description.checkArguments(
            for: "lib",
            graph: graph,
            partialArguments: [
                "-module-name", "lib",
                "-package-name", "pkg",
                "-emit-dependencies",
                "-emit-module",
                "-emit-module-path", AbsolutePath("/path/to/build/\(plan.destinationBuildParameters.triple)/debug/Modules/lib.swiftmodule").pathString
            ],
            resources: [.init(filePath: "/Pkg/Sources/lib/Resources/some_file.txt")],
            ignoredFiles: [.init(filePath: "/Pkg/Sources/lib/lib.docc")],
            otherFiles: [.init(filePath: "/Pkg/Sources/lib/README.md")],
            isPartOfRootPackage: true
        )
        try description.checkArguments(
            for: "plugin",
            graph: graph,
            partialArguments: [
                "-I", AbsolutePath("/fake/pluginLibrary/path").pathString
            ],
            isPartOfRootPackage: true,
            destination: .host
        )
    }

    func testModuleTraversal() async throws {
        let fs = InMemoryFileSystem(
            emptyFiles:
            "/Pkg/Sources/exe/main.swift",
            "/Pkg/Sources/lib/lib.swift",
            "/Pkg/Plugins/plugin/plugin.swift"
        )

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    targets: [
                        TargetDescription(name: "exe", dependencies: ["lib"]),
                        TargetDescription(name: "lib", dependencies: []),
                        TargetDescription(
                            name: "plugin",
                            dependencies: ["exe"],
                            type: .plugin,
                            pluginCapability: .buildTool
                        ),
                    ]
                ),
            ],
            observabilityScope: observability.topScope
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let plan = try await BuildPlan(
            destinationBuildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            toolsBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let description = BuildDescription(buildPlan: plan, pluginConfiguration: try pluginConfiguration(fileSystem: fs))

        struct Result: Equatable {
            let moduleName: String
            let moduleDestination: BuildDestination
            let parentName: String?
            let parentDestination: BuildDestination?
        }

        var results: [Result] = []
        description.traverseModules { current, parent in
            results.append(
                Result(
                    moduleName: current.name,
                    moduleDestination: current.destination,
                    parentName: parent?.name,
                    parentDestination: parent?.destination
                )
            )
        }

        XCTAssertEqual(
            results,
            [
                Result(moduleName: "lib", moduleDestination: .target, parentName: nil, parentDestination: nil),
                Result(moduleName: "plugin", moduleDestination: .host, parentName: nil, parentDestination: nil),
                Result(moduleName: "exe", moduleDestination: .host, parentName: "plugin", parentDestination: .host),
                Result(moduleName: "lib", moduleDestination: .host, parentName: "exe", parentDestination: .host),
                Result(moduleName: "exe", moduleDestination: .target, parentName: nil, parentDestination: nil),
                Result(moduleName: "lib", moduleDestination: .target, parentName: "exe", parentDestination: .target),
            ]
        )
    }

    func testModuleTraversalRecordsDependencyOfVisitedNode() async throws {
        let fs = InMemoryFileSystem(
            emptyFiles:
            "/Pkg/Sources/exe/main.swift",
            "/Pkg/Sources/lib/lib.swift"
        )

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    targets: [
                        TargetDescription(name: "exe", dependencies: ["lib"]),
                        TargetDescription(name: "lib", dependencies: [])
                    ]
                ),
            ],
            observabilityScope: observability.topScope
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let plan = try await BuildPlan(
            destinationBuildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            toolsBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let description = BuildDescription(buildPlan: plan, pluginConfiguration: try pluginConfiguration(fileSystem: fs))

        struct Result: Equatable {
            let moduleName: String
            let parentName: String?
        }

        var results: [Result] = []
        description.traverseModules { current, parent in
            results.append(Result(moduleName: current.name, parentName: parent?.name))
        }

        XCTAssertEqual(
            results,
            [
                Result(moduleName: "lib", parentName: nil),
                Result(moduleName: "exe", parentName: nil),
                Result(moduleName: "lib", parentName: "exe"),
            ]
        )
    }

    func testLoadPackage() async throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Pkg/Sources/lib/lib.swift"
        )

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    toolsVersion: .v5_10,
                    targets: [
                        TargetDescription(
                            name: "lib",
                            dependencies: []
                        )
                    ]),
            ],
            observabilityScope: observability.topScope
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let destinationBuildParameters = mockBuildParameters(destination: .target, buildSystemKind: .native)
        try await withTemporaryDirectory { tmpDir in
            let pluginConfiguration = PluginConfiguration(
                scriptRunner: DefaultPluginScriptRunner(
                    fileSystem: fs,
                    cacheDir: tmpDir.appending("cache"),
                    toolchain: try UserToolchain.default
                ),
                workDirectory: tmpDir.appending("work"),
                disableSandbox: false
            )
            let scratchDirectory = tmpDir.appending(".build")

            let loaded = try await BuildDescription.load(
                destinationBuildParameters: destinationBuildParameters,
                toolsBuildParameters: mockBuildParameters(destination: .host, buildSystemKind: .native),
                packageGraph: graph,
                pluginConfiguration: pluginConfiguration,
                traitConfiguration: TraitConfiguration(),
                disableSandbox: false,
                scratchDirectory: scratchDirectory.asURL,
                fileSystem: fs,
                observabilityScope: observability.topScope
            )

            try loaded.description.checkArguments(
                for: "lib",
                graph: graph,
                partialArguments: [
                    "-module-name", "lib",
                    "-package-name", "pkg",
                    "-emit-dependencies",
                    "-emit-module",
                    "-emit-module-path", AbsolutePath("/path/to/build/\(destinationBuildParameters.triple)/debug/Modules/lib.swiftmodule").pathString
                ],
                isPartOfRootPackage: true
            )
        }
    }

    func testClangOutputPaths() async throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Pkg/Sources/lib/include/lib.h",
            "/Pkg/Sources/lib/lib.cpp"
        )

        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    toolsVersion: .v5_10,
                    targets: [
                        TargetDescription(
                            name: "lib",
                            dependencies: []
                        )
                    ]),
            ],
            observabilityScope: observability.topScope
        )
        XCTAssertNoDiagnostics(observability.diagnostics)
        let plan = try await BuildPlan(
            destinationBuildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            toolsBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        let description = BuildDescription(buildPlan: plan, pluginConfiguration: try pluginConfiguration(fileSystem: fs))

        let target = try XCTUnwrap(description.getBuildTarget(for: XCTUnwrap(graph.module(for: "lib")), destination: .target))
        XCTAssertEqual(target.compiler, .clang)
        XCTAssertEqual(target.sources.count, 1)
        XCTAssertEqual(target.sources.last?.outputFile?.lastPathComponent, "lib.cpp.o")
    }

    private func makeBuildDescription(
        emptyFiles: [String],
        packagePath: AbsolutePath = "/Pkg",
        targets: [TargetDescription],
        file: StaticString = #file,
        line: UInt = #line
    ) async throws -> SourceKitLSPAPI.BuildDescription {
        let fs = InMemoryFileSystem(emptyFiles: emptyFiles)
        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: packagePath,
                    toolsVersion: .v5_10,
                    targets: targets
                ),
            ],
            observabilityScope: observability.topScope
        )
        XCTAssertNoDiagnostics(observability.diagnostics, file: file, line: line)

        let plan = try await BuildPlan(
            destinationBuildParameters: mockBuildParameters(
                destination: .target,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            toolsBuildParameters: mockBuildParameters(
                destination: .host,
                buildSystemKind: .native,
                shouldLinkStaticSwiftStdlib: true
            ),
            graph: graph,
            fileSystem: fs,
            observabilityScope: observability.topScope
        )
        return try SourceKitLSPAPI.BuildDescription(
            buildPlan: plan,
            pluginConfiguration: self.pluginConfiguration(fileSystem: fs)
        )
    }

    func testFileAffectsBuildSettingsIgnoresHiddenEntriesWithRootTargetPath() async throws {
        let description = try await self.makeBuildDescription(
            emptyFiles: [
                "/Pkg/lib.swift",
                "/Pkg/Subdir/other.swift",
                "/Pkg/.build/debug/file.dat",
                "/Pkg/.hidden/other.swift",
                "/Pkg/Subdir/.hidden/other.swift",
                "/Pkg/.hidden.swift",
                "/Pkg/Subdir/.hidden.swift",
            ],
            targets: [TargetDescription(name: "lib", path: ".")]
        )

        XCTAssertTrue(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/lib.swift").asURL))
        XCTAssertTrue(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Subdir/other.swift").asURL))
        XCTAssertTrue(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Package.swift").asURL))
        XCTAssertTrue(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Package.resolved").asURL))

        XCTAssertFalse(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg").asURL))
        XCTAssertFalse(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/.build").asURL))
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/.build/debug/file.dat").asURL)
        )
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/.hidden/other.swift").asURL)
        )
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Subdir/.hidden/other.swift").asURL)
        )
        XCTAssertFalse(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/.hidden.swift").asURL))
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Subdir/.hidden.swift").asURL)
        )
        XCTAssertFalse(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Other/file.swift").asURL))
    }

    func testFileAffectsBuildSettingsIgnoresHiddenEntriesUnderNormalTarget() async throws {
        let description = try await self.makeBuildDescription(
            emptyFiles: [
                "/Pkg/Sources/lib/lib.swift",
                "/Pkg/Sources/lib/Foo.bar.swift",
                "/Pkg/Sources/lib/.hidden/other.swift",
                "/Pkg/Sources/lib/.hidden.swift",
            ],
            targets: [TargetDescription(name: "lib")]
        )

        XCTAssertTrue(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Sources/lib/lib.swift").asURL)
        )
        XCTAssertTrue(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Sources/lib/Foo.bar.swift").asURL)
        )
        XCTAssertTrue(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Sources/lib/Sub/new.swift").asURL)
        )
        XCTAssertTrue(description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Package.swift").asURL))

        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/Pkg/Sources/lib/.hidden/other.swift").asURL
            )
        )
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/Pkg/Sources/lib/Sub/.hidden/other.swift").asURL
            )
        )
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Sources/lib/.hidden.swift").asURL)
        )
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/Sources/lib/.DS_Store").asURL)
        )
        XCTAssertFalse(
            description.fileAffectsSwiftOrClangBuildSettings(AbsolutePath("/Pkg/.build/debug/file.dat").asURL)
        )
    }

    func testFileAffectsBuildSettingsAllowsPackageInsideHiddenAncestorDirectory() async throws {
        let normalTargetDescription = try await self.makeBuildDescription(
            emptyFiles: [
                "/.hidden-workspace/Pkg/Sources/lib/lib.swift",
                "/.hidden-workspace/Pkg/Sources/lib/.hidden/other.swift",
                "/.hidden-workspace/Pkg/Sources/lib/.hidden.swift",
            ],
            packagePath: "/.hidden-workspace/Pkg",
            targets: [TargetDescription(name: "lib")]
        )

        XCTAssertTrue(
            normalTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/Sources/lib/lib.swift").asURL
            )
        )
        XCTAssertTrue(
            normalTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/Sources/lib/Sub/new.swift").asURL
            )
        )
        XCTAssertTrue(
            normalTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/Package.swift").asURL
            )
        )
        XCTAssertFalse(
            normalTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/Sources/lib/.hidden/other.swift").asURL
            )
        )
        XCTAssertFalse(
            normalTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/Sources/lib/.hidden.swift").asURL
            )
        )

        let rootTargetDescription = try await self.makeBuildDescription(
            emptyFiles: [
                "/.hidden-workspace/Pkg/lib.swift",
                "/.hidden-workspace/Pkg/.build/debug/file.dat",
                "/.hidden-workspace/Pkg/.hidden.swift",
            ],
            packagePath: "/.hidden-workspace/Pkg",
            targets: [TargetDescription(name: "lib", path: ".")]
        )

        XCTAssertTrue(
            rootTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/lib.swift").asURL
            )
        )
        XCTAssertFalse(
            rootTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/.build/debug/file.dat").asURL
            )
        )
        XCTAssertFalse(
            rootTargetDescription.fileAffectsSwiftOrClangBuildSettings(
                AbsolutePath("/.hidden-workspace/Pkg/.hidden.swift").asURL
            )
        )
    }
}

extension SourceKitLSPAPI.BuildDescription {
    @discardableResult func checkArguments(
        for targetName: String,
        graph: ModulesGraph,
        partialArguments: [String],
        resources: [URL] = [],
        ignoredFiles: [URL] = [],
        otherFiles: [URL] = [],
        isPartOfRootPackage: Bool,
        destination: BuildParameters.Destination = .target,
        file: StaticString = #file,
        line: UInt = #line
    ) throws -> Bool {
        let target = try XCTUnwrap(graph.module(for: targetName), file: file, line: line)
        let buildTarget = try XCTUnwrap(self.getBuildTarget(for: target, destination: destination), file: file, line: line)

        XCTAssertEqual(buildTarget.resources, resources, "build target \(targetName) contains unexpected resource files", file: file, line: line)
        XCTAssertEqual(buildTarget.ignored, ignoredFiles, "build target \(targetName) contains unexpected ignored files", file: file, line: line)
        XCTAssertEqual(buildTarget.others, otherFiles, "build target \(targetName) contains unexpected other files", file: file, line: line)

        guard let source = buildTarget.sources.first?.sourceFile else {
            XCTFail("build target \(targetName) contains no source files", file: file, line: line)
            return false
        }

        let arguments = try buildTarget.compileArguments(for: source)
        let result = arguments.contains(partialArguments)

        XCTAssertTrue(result, "could not match \(partialArguments) to actual arguments \(arguments)", file: file, line: line)
        XCTAssertEqual(buildTarget.isPartOfRootPackage, isPartOfRootPackage, file: file, line: line)
        return result
    }
}
