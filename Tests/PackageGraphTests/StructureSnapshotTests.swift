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

import Basics
@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly) @testable import PackageGraph
import PackageModel
import Testing
import _InternalTestSupport

@Suite
struct StructureSnapshotTests {
    /// A `Set` lists its elements in a different order in each process, so describing a trait condition with its
    /// default description would give the module a different snapshot, and the PIF a different cache key, every run.
    @Test
    func traitConditionsAreDescribedInOrder() throws {
        let fileSystem = InMemoryFileSystem(emptyFiles: [
            "/MyPkg/Sources/App/main.swift",
            "/MyPkg/Sources/Lib/lib.swift",
        ])
        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fileSystem,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "MyPkg",
                    path: "/MyPkg",
                    toolsVersion: .v6_1,
                    targets: [
                        try TargetDescription(
                            name: "App",
                            dependencies: [
                                .target(name: "Lib", condition: .init(traits: ["Delta", "Alpha", "Charlie", "Bravo"])),
                            ],
                            type: .executable
                        ),
                        try TargetDescription(name: "Lib"),
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["Alpha", "Bravo", "Charlie", "Delta"]),
                        "Alpha", "Bravo", "Charlie", "Delta",
                    ]
                ),
            ],
            observabilityScope: observability.topScope,
            enabledTraitsMap: ["MyPkg": ["Alpha", "Bravo", "Charlie", "Delta"]]
        )
        #expect(observability.diagnostics.isEmpty)

        let app = try #require(graph.module(for: "App"))
        #expect(app.structureSnapshot.dependencies == [
            #"module mypkg Lib ["traits [\"Alpha\", \"Bravo\", \"Charlie\", \"Delta\"]"]"#,
        ])
    }
}
