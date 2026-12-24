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

import _InternalTestSupport
import Basics
import PackageModel
import XCTest
import Testing

extension WorkspaceTests {
    func testTraitConfigurationExists_NoDefaultTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Foo",
                    targets: [
                        MockTarget(
                            name: "Foo",
                            dependencies: [
                                .product(
                                    name: "Baz",
                                    package: "Baz",
                                    // Trait1 enabled; should be present in list of dependencies
                                    condition: .init(traits: ["Trait1"])
                                ),
                                .product(
                                    name: "Boo",
                                    package: "Boo",
                                    // Trait2 disabled; should remove this dependency from graph
                                    condition: .init(traits: ["Trait2"])
                                ),
                            ]
                        ),
                        MockTarget(name: "Bar", dependencies: ["Baz"]),
                    ],
                    products: [
                        MockProduct(name: "Foo", modules: ["Foo", "Bar"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Baz", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Boo", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: ["Trait1", "Trait2"]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Baz",
                    targets: [
                        MockTarget(name: "Baz"),
                    ],
                    products: [
                        MockProduct(name: "Baz", modules: ["Baz"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
                MockPackage(
                    name: "Boo",
                    targets: [
                        MockTarget(name: "Boo"),
                    ],
                    products: [
                        MockProduct(name: "Boo", modules: ["Boo"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
            ],
            // Only Trait1 is configured to be enabled; since `pruneDependencies` is false
            // by default, there will be unused dependencies present
            traitConfiguration: .init(enabledTraits: ["Trait1"], enableAllTraits: false)
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Baz", requirement: .exact("1.0.0"), products: .specific(["Baz"])),
        ]

        try await workspace.checkPackageGraph(roots: ["Foo"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Foo")
                result.check(packages: "Baz", "Foo")
                result.check(modules: "Bar", "Baz", "Foo")
                result.checkTarget("Foo") { result in result.check(dependencies: "Baz") }
                result.checkTarget("Bar") { result in result.check(dependencies: "Baz") }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "baz", at: .checkout(.version("1.0.0")))
        }
    }

    func testTraitConfigurationExists_WithDefaultTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Foo",
                    targets: [
                        MockTarget(
                            name: "Foo",
                            dependencies: [
                                .product(
                                    name: "Baz",
                                    package: "Baz",
                                    condition: .init(traits: ["Trait1"])
                                ),
                                .product(
                                    name: "Boo",
                                    package: "Boo",
                                    condition: .init(traits: ["Trait2"])
                                ),
                            ]
                        ),
                        MockTarget(name: "Bar", dependencies: ["Baz"]),
                    ],
                    products: [
                        MockProduct(name: "Foo", modules: ["Foo", "Bar"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Baz", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Boo", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [.init(name: "default", enabledTraits: ["Trait2"]), "Trait1", "Trait2"]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Baz",
                    targets: [
                        MockTarget(name: "Baz"),
                    ],
                    products: [
                        MockProduct(name: "Baz", modules: ["Baz"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
                MockPackage(
                    name: "Boo",
                    targets: [
                        MockTarget(name: "Boo"),
                    ],
                    products: [
                        MockProduct(name: "Boo", modules: ["Boo"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
            ],
            // Trait configuration overrides default traits; all traits set to enabled.
            traitConfiguration: .init(enabledTraits: [], enableAllTraits: true),
            // With this configuration, no dependencies are unused so nothing should be pruned
            // despite the `pruneDependencies` flag being set to true.
            pruneDependencies: true
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Baz", requirement: .exact("1.0.0"), products: .specific(["Baz"])),
            .sourceControl(path: "./Boo", requirement: .exact("1.0.0"), products: .specific(["Boo"])),
        ]

        try await workspace.checkPackageGraph(roots: ["Foo"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Foo")
                result.check(packages: "Baz", "Foo", "Boo")
                result.check(modules: "Bar", "Baz", "Boo", "Foo")
                result.checkTarget("Foo") { result in result.check(dependencies: "Baz", "Boo") }
                result.checkTarget("Bar") { result in result.check(dependencies: "Baz") }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "baz", at: .checkout(.version("1.0.0")))
            result.check(dependency: "boo", at: .checkout(.version("1.0.0")))
        }
    }

    func testTraitConfiguration_WithPrunedDependencies() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Foo",
                    targets: [
                        MockTarget(
                            name: "Foo",
                            dependencies: [
                                .product(
                                    name: "Baz",
                                    package: "Baz",
                                    condition: .init(traits: ["Trait1"])
                                ),
                                .product(
                                    name: "Boo",
                                    package: "Boo",
                                    condition: .init(traits: ["Trait2"])
                                ),
                            ]
                        ),
                        MockTarget(name: "Bar", dependencies: ["Baz"]),
                    ],
                    products: [
                        MockProduct(name: "Foo", modules: ["Foo", "Bar"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Baz", requirement: .upToNextMajor(from: "1.0.0")),
                        // unused dependency due to trait guarding; should be omitted
                        .sourceControl(path: "./Boo", requirement: .upToNextMajor(from: "1.0.0")),
                        // unused dependency; should be omitted
                        .sourceControl(path: "./Bam", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [.init(name: "default", enabledTraits: ["Trait2"]), "Trait1", "Trait2"]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Baz",
                    targets: [
                        MockTarget(name: "Baz"),
                    ],
                    products: [
                        MockProduct(name: "Baz", modules: ["Baz"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
            ],
            // Trait configuration overrides default traits; no traits enabled
            traitConfiguration: .init(enabledTraits: [], enableAllTraits: false),
            pruneDependencies: true
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Baz", requirement: .exact("1.0.0"), products: .specific(["Baz"])),
            .sourceControl(path: "./Boo", requirement: .exact("1.0.0"), products: .specific(["Boo"])),
        ]

        try await workspace.checkPackageGraph(roots: ["Foo"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Foo")
                result.check(packages: "Baz", "Foo")
                result.check(modules: "Bar", "Baz", "Foo")
                result.checkTarget("Foo") { result in result.check(dependencies: []) }
                result.checkTarget("Bar") { result in result.check(dependencies: "Baz") }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "baz", at: .checkout(.version("1.0.0")))
        }
    }

    func testNoTraitConfiguration_WithDefaultTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Foo",
                    targets: [
                        MockTarget(
                            name: "Foo",
                            dependencies: [
                                .product(
                                    name: "Baz",
                                    package: "Baz",
                                    condition: .init(traits: ["Trait1"]) // Baz dependency guarded by traits.
                                ),
                                .product(
                                    name: "Boo",
                                    package: "Boo",
                                    condition: .init(traits: ["Trait2"])
                                ),
                            ]
                        ),
                        MockTarget(name: "Bar", dependencies: ["Baz"]), // Baz dependency not guarded by traits.
                    ],
                    products: [
                        MockProduct(name: "Foo", modules: ["Foo", "Bar"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Baz", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Boo", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [.init(name: "default", enabledTraits: ["Trait2"]), "Trait1", "Trait2"]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Baz",
                    targets: [
                        MockTarget(name: "Baz"),
                    ],
                    products: [
                        MockProduct(name: "Baz", modules: ["Baz"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
                MockPackage(
                    name: "Boo",
                    targets: [
                        MockTarget(name: "Boo"),
                    ],
                    products: [
                        MockProduct(name: "Boo", modules: ["Boo"]),
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
            ]
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Baz", requirement: .exact("1.0.0"), products: .specific(["Baz"])),
            .sourceControl(path: "./Boo", requirement: .exact("1.0.0"), products: .specific(["Boo"])),
        ]
        try await workspace.checkPackageGraph(roots: ["Foo"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Foo")
                result.check(packages: "Baz", "Boo", "Foo")
                result.check(modules: "Bar", "Baz", "Boo", "Foo")
                result.checkTarget("Foo") { result in result.check(dependencies: "Boo") }
                result.checkTarget("Bar") { result in result.check(dependencies: "Baz") }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "baz", at: .checkout(.version("1.0.0")))
        }
    }

    func testInvalidTrait_WhenParentPackageEnablesTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Foo",
                    targets: [
                        MockTarget(
                            name: "Foo",
                            dependencies: [
                                .product(
                                    name: "Baz",
                                    package: "Baz",
                                    condition: .init(traits: ["Trait1"])
                                ),
                            ]
                        ),
                        MockTarget(name: "Bar", dependencies: ["Baz"]),
                    ],
                    products: [
                        MockProduct(name: "Foo", modules: ["Foo", "Bar"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Baz", requirement: .upToNextMajor(from: "1.0.0"), traits: ["TraitNotFound"]),
                    ],
                    traits: [.init(name: "default", enabledTraits: ["Trait2"]), "Trait1", "Trait2"]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Baz",
                    targets: [
                        MockTarget(name: "Baz"),
                    ],
                    products: [
                        MockProduct(name: "Baz", modules: ["Baz"]),
                    ],
                    traits: ["TraitFound"],
                    versions: ["1.0.0", "1.5.0"]
                ),
            ]
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Baz", requirement: .exact("1.0.0"), products: .specific(["Baz"]), traits: ["TraitFound"]),
        ]

        try await workspace.checkPackageGraphFailure(roots: ["Foo"], deps: deps) { diagnostics in
            testDiagnostics(diagnostics) { result in
                result.check(diagnostic: .equal("Trait 'TraitNotFound' enabled by package 'foo' (Foo) is not declared by package 'baz' (Baz). The available traits declared by this package are: TraitFound."), severity: .error)
            }
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "baz", at: .checkout(.version("1.0.0")))
        }
    }

    func testInvalidTraitConfiguration_ForRootPackage() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Foo",
                    targets: [
                        MockTarget(
                            name: "Foo",
                            dependencies: [
                                .product(
                                    name: "Baz",
                                    package: "Baz",
                                    condition: .init(traits: ["Trait1"])
                                ),
                            ]
                        ),
                        MockTarget(name: "Bar", dependencies: ["Baz"]),
                    ],
                    products: [
                        MockProduct(name: "Foo", modules: ["Foo", "Bar"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Baz", requirement: .upToNextMajor(from: "1.0.0"), traits: ["TraitFound"]),
                    ],
                    traits: [.init(name: "default", enabledTraits: ["Trait2"]), "Trait1", "Trait2"]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Baz",
                    targets: [
                        MockTarget(name: "Baz"),
                    ],
                    products: [
                        MockProduct(name: "Baz", modules: ["Baz"]),
                    ],
                    traits: ["TraitFound"],
                    versions: ["1.0.0", "1.5.0"]
                ),
            ],
            // Trait configuration containing trait that isn't defined in the root package.
            traitConfiguration: .enabledTraits(["TraitNotFound"]),
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Baz", requirement: .exact("1.0.0"), products: .specific(["Baz"]), traits: ["TraitFound"]),
        ]

        try await workspace.checkPackageGraphFailure(roots: ["Foo"], deps: deps) { diagnostics in
            testDiagnostics(diagnostics) { result in
                result.check(diagnostic: .equal("Trait 'TraitNotFound' enabled by command-line trait configuration is not declared by package 'foo' (Foo). The available traits declared by this package are: Trait1, Trait2, default."), severity: .error)
            }
        }
    }

    func testManyTraitsEnableTargetDependency() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        func createMockWorkspace(_ traitConfiguration: TraitConfiguration) async throws -> MockWorkspace {
            try await MockWorkspace(
                sandbox: sandbox,
                fileSystem: fs,
                roots: [
                    MockPackage(
                        name: "Cereal",
                        targets: [
                            MockTarget(
                                name: "Wheat",
                                dependencies: [
                                    .product(
                                        name: "Icing",
                                        package: "Sugar",
                                        condition: .init(traits: ["BreakfastOfChampions", "DontTellMom"])
                                    ),
                                ]
                            ),
                        ],
                        products: [
                            MockProduct(name: "YummyBreakfast", modules: ["Wheat"])
                        ],
                        dependencies: [
                            .sourceControl(path: "./Sugar", requirement: .upToNextMajor(from: "1.0.0")),
                        ],
                        traits: ["BreakfastOfChampions", "DontTellMom"]
                    ),
                ],
                packages: [
                    MockPackage(
                        name: "Sugar",
                        targets: [
                            MockTarget(name: "Icing"),
                        ],
                        products: [
                            MockProduct(name: "Icing", modules: ["Icing"]),
                        ],
                        versions: ["1.0.0", "1.5.0"]
                    ),
                ],
                traitConfiguration: traitConfiguration
            )
        }


        let deps: [MockDependency] = [
            .sourceControl(path: "./Sugar", requirement: .exact("1.0.0"), products: .specific(["Icing"])),
        ]

        let workspaceOfChampions = try await createMockWorkspace(.enabledTraits(["BreakfastOfChampions"]))
        try await workspaceOfChampions.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal", "sugar")
                result.check(modules: "Wheat", "Icing")
                result.check(products: "YummyBreakfast", "Icing")
                result.checkTarget("Wheat") { result in
                    result.check(dependencies: "Icing")
                }
            }
        }

        let dontTellMomAboutThisWorkspace = try await createMockWorkspace(.enabledTraits(["DontTellMom"]))
        try await dontTellMomAboutThisWorkspace.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal", "sugar")
                result.check(modules: "Wheat", "Icing")
                result.check(products: "YummyBreakfast", "Icing")
                result.checkTarget("Wheat") { result in
                    result.check(dependencies: "Icing")
                }
            }
        }

        let allEnabledTraitsWorkspace = try await createMockWorkspace(.enableAllTraits)
        try await allEnabledTraitsWorkspace.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal", "sugar")
                result.check(modules: "Wheat", "Icing")
                result.check(products: "YummyBreakfast", "Icing")
                result.checkTarget("Wheat") { result in
                    result.check(dependencies: "Icing")
                }
            }
        }

        let noSugarForBreakfastWorkspace = try await createMockWorkspace(.disableAllTraits)
        try await noSugarForBreakfastWorkspace.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal")
                result.check(modules: "Wheat")
                result.check(products: "YummyBreakfast")
            }
        }
    }

    /// Tests that different trait configurations correctly control which conditional dependencies are included.
    /// Verifies that enabling different traits (BreakfastOfChampions vs Healthy) includes different
    /// dependencies, and that both are included with `enableAllTraits` while neither is included with `disableAllTraits`.
    func testTraitsConditionalDependencies() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        func createMockWorkspace(_ traitConfiguration: TraitConfiguration) async throws -> MockWorkspace {
            try await MockWorkspace(
                sandbox: sandbox,
                fileSystem: fs,
                roots: [
                    MockPackage(
                        name: "Cereal",
                        targets: [
                            MockTarget(
                                name: "Wheat",
                                dependencies: [
                                    .product(
                                        name: "Icing",
                                        package: "Sugar",
                                        condition: .init(traits: ["BreakfastOfChampions"])
                                    ),
                                    .product(
                                        name: "Raisin",
                                        package: "Fruit",
                                        condition: .init(traits: ["Healthy"])
                                    )
                                ]
                            ),
                        ],
                        products: [
                            MockProduct(name: "YummyBreakfast", modules: ["Wheat"])
                        ],
                        dependencies: [
                            .sourceControl(path: "./Sugar", requirement: .upToNextMajor(from: "1.0.0")),
                            .sourceControl(path: "./Fruit", requirement: .upToNextMajor(from: "1.0.0")),
                        ],
                        traits: ["Healthy", "BreakfastOfChampions"]
                    ),
                ],
                packages: [
                    MockPackage(
                        name: "Sugar",
                        targets: [
                            MockTarget(name: "Icing"),
                        ],
                        products: [
                            MockProduct(name: "Icing", modules: ["Icing"]),
                        ],
                        versions: ["1.0.0", "1.5.0"]
                    ),
                    MockPackage(
                        name: "Fruit",
                        targets: [
                            MockTarget(name: "Raisin"),
                        ],
                        products: [
                            MockProduct(name: "Raisin", modules: ["Raisin"]),
                        ],
                        versions: ["1.0.0", "1.2.0"]
                    ),
                ],
                traitConfiguration: traitConfiguration
            )
        }


        let deps: [MockDependency] = [
            .sourceControl(path: "./Sugar", requirement: .exact("1.0.0"), products: .specific(["Icing"])),
            .sourceControl(path: "./Fruit", requirement: .exact("1.0.0"), products: .specific(["Raisin"])),
        ]

        let workspaceOfChampions = try await createMockWorkspace(.enabledTraits(["BreakfastOfChampions"]))
        try await workspaceOfChampions.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal", "sugar")
                result.check(modules: "Wheat", "Icing")
                result.checkTarget("Wheat") { result in
                    result.check(dependencies: "Icing")
                }
            }
        }

        let healthyWorkspace = try await createMockWorkspace(.enabledTraits(["Healthy"]))
        try await healthyWorkspace.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal", "fruit")
                result.check(modules: "Wheat", "Raisin")
                result.check(products: "YummyBreakfast", "Raisin")
                result.checkTarget("Wheat") { result in
                    result.check(dependencies: "Raisin")
                }
            }
        }

        let allEnabledTraitsWorkspace = try await createMockWorkspace(.enableAllTraits)
        try await allEnabledTraitsWorkspace.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal", "sugar", "fruit")
                result.check(modules: "Wheat", "Icing", "Raisin")
                result.check(products: "YummyBreakfast", "Icing", "Raisin")
                result.checkTarget("Wheat") { result in
                    result.check(dependencies: "Icing", "Raisin")
                }
            }
        }

        let boringBreakfastWorkspace = try await createMockWorkspace(.disableAllTraits)
        try await boringBreakfastWorkspace.checkPackageGraph(roots: ["Cereal"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Cereal")
                result.check(packages: "cereal")
                result.check(modules: "Wheat")
                result.check(products: "YummyBreakfast")
            }
        }
    }

    /// Tests that default traits of a dependency package are automatically enabled when
    ////  the parent doesn't specify traits.
    /// Verifies that the default trait enables its configured traits (Enabled1 and
    /// Enabled2), which in turn enables trait-guarded dependencies in the dependency's package graph.
    func testDefaultTraitsEnabledInPackageDependency() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "RootPackage",
                    targets: [
                        MockTarget(
                            name: "MyTarget",
                            dependencies: [
                                .product(
                                    name: "MyProduct",
                                    package: "PackageWithDefaultTraits",
                                ),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "RootProduct", modules: ["MyTarget"])
                    ],
                    dependencies: [
                        .sourceControl(path: "./PackageWithDefaultTraits", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                ),
            ],
            packages: [
                MockPackage(
                    name: "PackageWithDefaultTraits",
                    targets: [
                        MockTarget(
                            name: "PackageTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedDependency",
                                    condition: .init(traits: ["Enabled1"])
                                )
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "MyProduct", modules: ["PackageTarget"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./GuardedDependency", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: [
                        "Enabled1",
                        "Enabled2",
                        TraitDescription(name: "default", enabledTraits: ["Enabled1", "Enabled2"]),
                        "NotEnabled"
                    ],
                    versions: ["1.0.0", "1.5.0"]
                ),
                MockPackage(
                    name: "GuardedDependency",
                    targets: [
                        MockTarget(
                            name: "GuardedTarget"
                        )
                    ],
                    products: [
                        MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])
                    ],
                    versions: ["1.0.0", "1.5.0"]
                )
            ],
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./PackageWithDefaultTraits", requirement: .upToNextMajor(from: "1.0.0")),
        ]

        try await workspace.checkPackageGraph(roots: ["RootPackage"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "RootPackage")
                result.checkPackage("PackageWithDefaultTraits") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on resolved package \(package.identity.description) that is expected to have enabled traits.")
                        return
                    }

                    let deps = package.dependencies
                    XCTAssertEqual(deps, [PackageIdentity(urlString: "./GuardedDependency")])
                    XCTAssertEqual(enabledTraits, ["Enabled1", "Enabled2"])
                }
            }
        }
    }

    /// Tests the unified trait system where one parent disables default traits with []
    /// while another parent doesn't specify traits (defaults to default traits).
    /// The resulting EnabledTraitsMap should have both disablers AND enabled default traits.
    func testDefaultTraitDisablersCoexistWithDefaultTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "RootPackage",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "Parent1Product", package: "Parent1"),
                                .product(name: "Parent2Product", package: "Parent2"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "RootProduct", modules: ["RootTarget"])
                    ],
                    dependencies: [
                        .sourceControl(path: "./Parent1", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Parent2", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Parent1",
                    targets: [
                        MockTarget(
                            name: "Parent1Target",
                            dependencies: [
                                .product(name: "ChildProduct", package: "ChildPackage")
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "Parent1Product", modules: ["Parent1Target"])
                    ],
                    dependencies: [
                        // Parent1 explicitly disables ChildPackage's traits with []
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"), traits: [])
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Parent2",
                    targets: [
                        MockTarget(
                            name: "Parent2Target",
                            dependencies: [
                                .product(name: "ChildProduct", package: "ChildPackage")
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "Parent2Product", modules: ["Parent2Target"])
                    ],
                    dependencies: [
                        // Parent2 doesn't specify traits, so ChildPackage defaults to default traits
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "ChildPackage",
                    targets: [
                        MockTarget(
                            name: "ChildTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedDependency",
                                    condition: .init(traits: ["Feature1"])
                                )
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "ChildProduct", modules: ["ChildTarget"])
                    ],
                    dependencies: [
                        .sourceControl(path: "./GuardedDependency", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: [
                        "Feature1",
                        "Feature2",
                        TraitDescription(name: "default", enabledTraits: ["Feature1"])
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "GuardedDependency",
                    targets: [
                        MockTarget(name: "GuardedTarget")
                    ],
                    products: [
                        MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])
                    ],
                    versions: ["1.0.0"]
                )
            ]
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Parent1", requirement: .exact("1.0.0")),
            .sourceControl(path: "./Parent2", requirement: .exact("1.0.0")),
        ]

        try await workspace.checkPackageGraph(roots: ["RootPackage"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "RootPackage")
                result.check(packages: "RootPackage", "Parent1", "Parent2", "ChildPackage", "GuardedDependency")

                // Verify ChildPackage has default traits enabled (from Parent2)
                result.checkPackage("ChildPackage") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on ChildPackage")
                        return
                    }

                    // Should contain Feature1 from default trait (enabled by Parent2)
                    XCTAssertEqual(enabledTraits, ["Feature1"])

                    // Verify the dependency on GuardedDependency is included
                    let deps = package.dependencies
                    XCTAssertEqual(deps, [PackageIdentity(urlString: "./GuardedDependency")])
                }

                // The graph should include GuardedDependency since Feature1 is enabled
                result.check(modules: "RootTarget", "Parent1Target", "Parent2Target", "ChildTarget", "GuardedTarget")
            }
        }
    }

    /// Verifies that when a parent requests defaults (doesn't specify traits),
    /// the defaults are properly expanded when the dependency's manifest loads.
    /// The "default" trait itself should never appear in the final enabled traits list.
    func testDefaultTraitSettersFlattenedOnManifestLoad() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "RootPackage",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "ChildProduct", package: "ChildPackage")]
                        ),
                    ],
                    products: [MockProduct(name: "RootProduct", modules: ["RootTarget"])],
                    dependencies: [
                        // Root doesn't specify traits - wants defaults
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "ChildPackage",
                    targets: [
                        MockTarget(name: "ChildTarget"),
                    ],
                    products: [MockProduct(name: "ChildProduct", modules: ["ChildTarget"])],
                    traits: [
                        // Default trait enables Feature1
                        .init(name: "default", enabledTraits: ["Feature1"]),
                        .init(name: "Feature1"),
                    ],
                    versions: ["1.0.0"]
                ),
            ]
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"))
        ]

        try await workspace.checkPackageGraph(roots: ["RootPackage"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "RootPackage")
                result.check(packages: "RootPackage", "ChildPackage")

                // Verify ChildPackage has Feature1 enabled (from expanded default)
                // The "default" trait should NOT appear - it should be flattened to Feature1
                result.checkPackage("ChildPackage") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on ChildPackage")
                        return
                    }

                    // Should contain Feature1 (expanded from default)
                    XCTAssertTrue(enabledTraits.contains("Feature1"))
                    // Should NOT contain "default" - it should be flattened
                    XCTAssertFalse(enabledTraits.contains("default"))
                    // Should only have Feature1
                    XCTAssertEqual(enabledTraits.count, 1)
                }
            }
        }
    }

    /// Verifies that when multiple parents don't specify traits (want defaults),
    /// all their default requests are tracked and the result is the same regardless of load order.
    /// The "default" trait should be flattened to the actual traits it enables.
    func testMultipleDefaultTraitSettersOrderIndependent() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "RootPackage",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "Parent1Product", package: "Parent1"),
                                .product(name: "Parent2Product", package: "Parent2"),
                            ]
                        ),
                    ],
                    products: [MockProduct(name: "RootProduct", modules: ["RootTarget"])],
                    dependencies: [
                        .sourceControl(path: "./Parent1", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Parent2", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Parent1",
                    targets: [
                        MockTarget(
                            name: "Parent1Target",
                            dependencies: [.product(name: "ChildProduct", package: "ChildPackage")]
                        ),
                    ],
                    products: [MockProduct(name: "Parent1Product", modules: ["Parent1Target"])],
                    dependencies: [
                        // Parent1 doesn't specify traits - wants defaults
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Parent2",
                    targets: [
                        MockTarget(
                            name: "Parent2Target",
                            dependencies: [.product(name: "ChildProduct", package: "ChildPackage")]
                        ),
                    ],
                    products: [MockProduct(name: "Parent2Product", modules: ["Parent2Target"])],
                    dependencies: [
                        // Parent2 also doesn't specify traits - wants defaults
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "ChildPackage",
                    targets: [MockTarget(name: "ChildTarget")],
                    products: [MockProduct(name: "ChildProduct", modules: ["ChildTarget"])],
                    traits: [
                        .init(name: "default", enabledTraits: ["Feature1"]),
                        .init(name: "Feature1"),
                    ],
                    versions: ["1.0.0"]
                ),
            ]
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Parent1", requirement: .upToNextMajor(from: "1.0.0")),
            .sourceControl(path: "./Parent2", requirement: .upToNextMajor(from: "1.0.0")),
        ]

        try await workspace.checkPackageGraph(roots: ["RootPackage"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.checkPackage("ChildPackage") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on ChildPackage")
                        return
                    }

                    // Should have Feature1 enabled from both parents wanting defaults
                    XCTAssertTrue(enabledTraits.contains("Feature1"))
                    // Should NOT contain "default" - it should be flattened
                    XCTAssertFalse(enabledTraits.contains("default"))
                }
            }
        }
    }

    /// Verifies that when all parents disable traits, no defaults are enabled.
    /// The final enabled traits should be empty.
    func testAllParentsDisableDefaultTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "RootPackage",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "Parent1Product", package: "Parent1"),
                                .product(name: "Parent2Product", package: "Parent2"),
                            ]
                        ),
                    ],
                    products: [MockProduct(name: "RootProduct", modules: ["RootTarget"])],
                    dependencies: [
                        .sourceControl(path: "./Parent1", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Parent2", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Parent1",
                    targets: [
                        MockTarget(
                            name: "Parent1Target",
                            dependencies: [.product(name: "ChildProduct", package: "ChildPackage")]
                        ),
                    ],
                    products: [MockProduct(name: "Parent1Product", modules: ["Parent1Target"])],
                    dependencies: [
                        // Parent1 disables all traits
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"), traits: [])
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Parent2",
                    targets: [
                        MockTarget(
                            name: "Parent2Target",
                            dependencies: [.product(name: "ChildProduct", package: "ChildPackage")]
                        ),
                    ],
                    products: [MockProduct(name: "Parent2Product", modules: ["Parent2Target"])],
                    dependencies: [
                        // Parent2 also disables all traits
                        .sourceControl(path: "./ChildPackage", requirement: .upToNextMajor(from: "1.0.0"), traits: [])
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "ChildPackage",
                    targets: [MockTarget(name: "ChildTarget")],
                    products: [MockProduct(name: "ChildProduct", modules: ["ChildTarget"])],
                    traits: [
                        .init(name: "default", enabledTraits: ["Feature1"]),
                        .init(name: "Feature1"),
                    ],
                    versions: ["1.0.0"]
                ),
            ]
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Parent1", requirement: .upToNextMajor(from: "1.0.0")),
            .sourceControl(path: "./Parent2", requirement: .upToNextMajor(from: "1.0.0")),
        ]

        try await workspace.checkPackageGraph(roots: ["RootPackage"], deps: deps) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.checkPackage("ChildPackage") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on ChildPackage")
                        return
                    }

                    // Should have NO traits enabled (both parents disabled)
                    XCTAssertTrue(enabledTraits.isEmpty)
                }
            }
        }
    }

    func testTraitGuardedPackageDependency_NotInManagedDependencies() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedPackage",
                                    condition: .init(traits: ["DisabledTrait"])
                                )
                            ]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./GuardedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["DisabledTrait"]
                )
            ],
            packages: [
                MockPackage(
                    name: "GuardedPackage",
                    targets: [MockTarget(name: "GuardedTarget")],
                    products: [MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])],
                    versions: ["1.0.0"]
                )
            ],
            traitConfiguration: .disableAllTraits,  // DisabledTrait is off
            pruneDependencies: true
        )

        // Verify package graph excludes the dependency
        try await workspace.checkPackageGraph(roots: ["Root"], deps: []) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root")  // GuardedPackage should not be here
                result.check(modules: "RootTarget")  // GuardedTarget should not be here
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        // Verify GuardedPackage is NOT in managed dependencies
        await workspace.checkManagedDependencies { result in
            // Should be empty - guarded package should not be downloaded
            result.checkEmpty()
        }
    }

    func testPartiallyGuardedPackageDependency_IsInManagedDeps() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "GuardedTarget",
                            dependencies: [
                                .product(
                                    name: "SharedProduct",
                                    package: "SharedPackage",
                                    condition: .init(traits: ["DisabledTrait"])
                                )
                            ]
                        ),
                        MockTarget(
                            name: "UnguardedTarget",
                            dependencies: [
                                .product(name: "SharedProduct", package: "SharedPackage")  // NO trait guard
                            ]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./SharedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["DisabledTrait"]
                )
            ],
            packages: [
                MockPackage(
                    name: "SharedPackage",
                    targets: [MockTarget(name: "SharedTarget")],
                    products: [MockProduct(name: "SharedProduct", modules: ["SharedTarget"])],
                    versions: ["1.0.0"]
                )
            ],
            traitConfiguration: .disableAllTraits,
            pruneDependencies: true
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./SharedPackage", requirement: .exact("1.0.0"), products: .specific(["SharedProduct"]))
        ]

        // Verify dependency IS included (due to non-guarded use)
        try await workspace.checkPackageGraph(roots: ["Root"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "SharedPackage")  // Should be present
                result.checkTarget("UnguardedTarget") { result in
                    result.check(dependencies: "SharedProduct")
                }
                result.checkTarget("GuardedTarget") { result in
                    result.check(dependencies: [])  // No deps due to disabled trait
                }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        // Verify SharedPackage IS in managed dependencies
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "sharedpackage", at: .checkout(.version("1.0.0")))
        }
    }

    func testTraitGuardedDependency_PruningFlagFalse_NotInManagedDeps() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedPackage",
                                    condition: .init(traits: ["DisabledTrait"])
                                )
                            ]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./GuardedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["DisabledTrait"]
                )
            ],
            packages: [
                MockPackage(
                    name: "GuardedPackage",
                    targets: [MockTarget(name: "GuardedTarget")],
                    products: [MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])],
                    versions: ["1.0.0"]
                )
            ],
            traitConfiguration: .disableAllTraits,
            pruneDependencies: false
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./GuardedPackage", requirement: .exact("1.0.0"), products: .specific(["GuardedProduct"]))
        ]

        try await workspace.checkPackageGraph(roots: ["Root"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root")
                result.check(modules: "RootTarget")  // GuardedTarget should not be a module
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        // Dependency is not downloaded when pruneDependencies=false
        await workspace.checkManagedDependencies { result in
            result.checkEmpty()
        }
    }

    func testTransitiveTraitGuardedDependency_NotDownloaded() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "IntermediateProduct", package: "Intermediate")]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./Intermediate", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["MyTrait"]
                )
            ],
            packages: [
                MockPackage(
                    name: "Intermediate",
                    targets: [
                        MockTarget(
                            name: "IntermediateTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedPackage",
                                    condition: .init(traits: ["OptionalFeature"])
                                )
                            ]
                        )
                    ],
                    products: [MockProduct(name: "IntermediateProduct", modules: ["IntermediateTarget"])],
                    dependencies: [
                        .sourceControl(path: "./GuardedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["OptionalFeature"],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "GuardedPackage",
                    targets: [MockTarget(name: "GuardedTarget")],
                    products: [MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])],
                    versions: ["1.0.0"]
                )
            ],
            traitConfiguration: .disableAllTraits,
            pruneDependencies: true
        )

        let deps: [MockDependency] = [
            .sourceControl(path: "./Intermediate", requirement: .exact("1.0.0"), products: .specific(["IntermediateProduct"]))
        ]

        try await workspace.checkPackageGraph(roots: ["Root"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "Intermediate")  // GuardedPackage should not be here
                result.check(modules: "RootTarget", "IntermediateTarget")  // No GuardedTarget
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        await workspace.checkManagedDependencies { result in
            result.check(dependency: "intermediate", at: .checkout(.version("1.0.0")))
            // GuardedPackage should NOT be in managed dependencies
        }
    }

    func testUpdatePackageNewTrait() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "IntermediateProduct", package: "Intermediate")]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./Intermediate", requirement: .range("1.0.0"..<"3.0.0")),
                    ],
                )
            ],
            packages: [
                MockPackage(
                    name: "Intermediate",
                    targets: [
                        MockTarget(
                            name: "IntermediateTarget",
                            dependencies: [
                                .product(
                                    name: "LoggingProduct",
                                    package: "LoggingTraitPackage",
                                )
                            ]
                        )
                    ],
                    products: [MockProduct(name: "IntermediateProduct", modules: ["IntermediateTarget"])],
                    dependencies: [
                        .sourceControl(path: "./LoggingTraitPackage", requirement: .upToNextMajor(from: "1.0.0"), traits: ["LoggingSupport"])
                    ],
                    versions: ["1.0.0", "1.0.1"]
                ),
                MockPackage(
                    name: "Intermediate",
                    targets: [
                        MockTarget(
                            name: "IntermediateTarget",
                            dependencies: [
                                .product(
                                    name: "LoggingProduct",
                                    package: "LoggingTraitPackage",
                                )
                            ]
                        )
                    ],
                    products: [MockProduct(name: "IntermediateProduct", modules: ["IntermediateTarget"])],
                    dependencies: [
                        .sourceControl(path: "./LoggingTraitPackage", requirement: .range("1.0.1"..<"3.0.0"), traits: ["Logging"])
                    ],
                    versions: ["2.0.0"]
                ),
                MockPackage(
                    name: "LoggingTraitPackage",
                    targets: [
                        MockTarget(
                            name: "LoggingTarget",
                            dependencies: [
                                .product(name: "GuardedProduct", package: "GuardedPackage", condition: .init(traits: ["LoggingSupport"]))
                            ]
                        )
                    ],
                    products: [MockProduct(name: "LoggingProduct", modules: ["LoggingTarget"])],
                    dependencies: [
                        .sourceControl(path: "./GuardedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["LoggingSupport"],
                    versions: ["1.0.0", "1.0.1"]
                ),
                MockPackage(
                    name: "LoggingTraitPackage",
                    targets: [
                        MockTarget(
                            name: "LoggingTarget",
                            dependencies: [
                                .product(name: "GuardedProduct", package: "GuardedPackage", condition: .init(traits: ["Logging"]))
                            ]
                        )
                    ],
                    products: [MockProduct(name: "LoggingProduct", modules: ["LoggingTarget"])],
                    dependencies: [
                        .sourceControl(path: "./GuardedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: ["Logging"],
                    versions: ["2.0.0", "2.1.0"]
                ),
                MockPackage(
                    name: "GuardedPackage",
                    targets: [MockTarget(name: "GuardedTarget")],
                    products: [MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])],
                    versions: ["1.0.0", "1.1.0"]
                )
            ],
        )

        // Use this dep reference to perform a fake update; unblocks guardedpackage
        let deps: [MockDependency] = [
            .sourceControl(path: "./Intermediate", requirement: .upToNextMajor(from: "1.0.0"))
        ]

        try await workspace.checkPackageGraph(roots: ["Root"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "Intermediate", "LoggingTraitPackage", "GuardedPackage")
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        await workspace.checkManagedDependencies { result in
            result.check(dependency: "intermediate", at: .checkout(.version("1.0.1")))
            result.check(dependency: "loggingtraitpackage", at: .checkout(.version("1.0.1")))
            result.check(dependency: "guardedpackage", at: .checkout(.version("1.1.0")))
        }

        try await workspace.checkUpdate(roots: ["Root"]) { diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
        }

        await workspace.checkManagedDependencies { result in
            result.check(dependency: "intermediate", at: .checkout(.version("2.0.0")))
            result.check(dependency: "loggingtraitpackage", at: .checkout(.version("2.1.0")))
            result.check(dependency: "guardedpackage", at: .checkout(.version("1.1.0")))
        }
    }

    func testUpdateWithRootDependencyGuardedByDefaultTrait() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedPackage",
                                    condition: .init(traits: ["EnabledByDefault"])
                                )
                            ]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./GuardedPackage", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["EnabledByDefault"]),
                        "EnabledByDefault",
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "GuardedPackage",
                    targets: [MockTarget(name: "GuardedTarget")],
                    products: [MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])],
                    versions: ["1.0.0", "1.1.0"]
                )
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "GuardedPackage")
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        try await workspace.checkUpdate(roots: ["Root"]) { diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
        }

        await workspace.checkManagedDependencies { result in
            result.check(dependency: "guardedpackage", at: .checkout(.version("1.1.0")))
        }
    }

    /// Console reaches Middle and Leaf with defaults before Proposal, one level deeper, enables the
    /// Middle trait that conditionally enables a Leaf trait. The first graph load must include it.
    func testConditionalTraitReachesPackageAlreadyLoadedWithDefaults() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "ServerProduct", package: "Server"),
                                .product(name: "ConsoleLoggerProduct", package: "Console"),
                            ]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./Server", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Console", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "Server",
                    targets: [
                        MockTarget(
                            name: "ServerTarget",
                            dependencies: [.product(name: "ProposalProduct", package: "Proposal")]
                        )
                    ],
                    products: [MockProduct(name: "ServerProduct", modules: ["ServerTarget"])],
                    dependencies: [
                        .sourceControl(path: "./Proposal", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Proposal",
                    targets: [
                        MockTarget(
                            name: "ProposalTarget",
                            dependencies: [.product(name: "MiddleProduct", package: "Middle")]
                        )
                    ],
                    products: [MockProduct(name: "ProposalProduct", modules: ["ProposalTarget"])],
                    dependencies: [
                        .sourceControl(
                            path: "./Middle",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["MiddleTrait"]
                        )
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Console",
                    targets: [
                        MockTarget(
                            name: "ConsoleKitTarget",
                            dependencies: [.product(name: "MiddleProduct", package: "Middle")]
                        ),
                        MockTarget(
                            name: "ConsoleLoggerTarget",
                            dependencies: [.product(name: "LeafProduct", package: "Leaf")]
                        ),
                    ],
                    products: [
                        MockProduct(name: "ConsoleKitProduct", modules: ["ConsoleKitTarget"]),
                        MockProduct(name: "ConsoleLoggerProduct", modules: ["ConsoleLoggerTarget"]),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Middle", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./Leaf", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Middle",
                    targets: [
                        MockTarget(
                            name: "MiddleTarget",
                            dependencies: [.product(name: "LeafProduct", package: "Leaf")]
                        )
                    ],
                    products: [MockProduct(name: "MiddleProduct", modules: ["MiddleTarget"])],
                    dependencies: [
                        .sourceControl(
                            path: "./Leaf",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: [.init(name: "LeafTrait", condition: .init(traits: ["MiddleTrait"]))]
                        )
                    ],
                    traits: [.init(name: "default", enabledTraits: []), "MiddleTrait"],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Leaf",
                    targets: [MockTarget(name: "LeafTarget")],
                    products: [MockProduct(name: "LeafProduct", modules: ["LeafTarget"])],
                    traits: [.init(name: "default", enabledTraits: []), "LeafTrait"],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(packages: "Root", "Server", "Proposal", "Console", "Middle", "Leaf")
                result.checkPackage("Middle") { package in
                    XCTAssertEqual(package.enabledTraits?.sorted(), ["MiddleTrait"])
                }
                result.checkPackage("Leaf") { package in
                    XCTAssertEqual(package.enabledTraits?.sorted(), ["LeafTrait"])
                }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
    }

    /// One parent asks for the shared package's defaults while another names a trait, so both
    /// requests have to survive regardless of which parent registers first.
    func testSharedDependencyExpandsTraitsRegisteredAfterItLoads() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "ParentAProduct", package: "ParentA"),
                                .product(name: "ParentBProduct", package: "ParentB"),
                            ]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./ParentA", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./ParentB", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "ParentA",
                    targets: [
                        MockTarget(
                            name: "ParentATarget",
                            dependencies: [.product(name: "SharedProduct", package: "Shared")]
                        )
                    ],
                    products: [MockProduct(name: "ParentAProduct", modules: ["ParentATarget"])],
                    dependencies: [
                        .sourceControl(path: "./Shared", requirement: .upToNextMajor(from: "1.0.0"))
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "ParentB",
                    targets: [
                        MockTarget(
                            name: "ParentBTarget",
                            dependencies: [.product(name: "SharedProduct", package: "Shared")]
                        )
                    ],
                    products: [MockProduct(name: "ParentBProduct", modules: ["ParentBTarget"])],
                    dependencies: [
                        .sourceControl(
                            path: "./Shared",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["TraitB"]
                        )
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Shared",
                    targets: [
                        MockTarget(
                            name: "SharedTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedDefaultProduct",
                                    package: "GuardedDefault",
                                    condition: .init(traits: ["TraitDefault"])
                                ),
                                .product(
                                    name: "GuardedCProduct",
                                    package: "GuardedC",
                                    condition: .init(traits: ["TraitC"])
                                ),
                            ]
                        )
                    ],
                    products: [MockProduct(name: "SharedProduct", modules: ["SharedTarget"])],
                    dependencies: [
                        .sourceControl(path: "./GuardedDefault", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./GuardedC", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["TraitDefault"]),
                        "TraitDefault",
                        .init(name: "TraitB", enabledTraits: ["TraitC"]),
                        "TraitC",
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "GuardedDefault",
                    targets: [MockTarget(name: "GuardedDefaultTarget")],
                    products: [MockProduct(name: "GuardedDefaultProduct", modules: ["GuardedDefaultTarget"])],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "GuardedC",
                    targets: [MockTarget(name: "GuardedCTarget")],
                    products: [MockProduct(name: "GuardedCProduct", modules: ["GuardedCTarget"])],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(
                    packages: "Root", "ParentA", "ParentB", "Shared", "GuardedDefault", "GuardedC"
                )
                result.checkPackage("Shared") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on Shared package.")
                        return
                    }

                    XCTAssertEqual(enabledTraits.sorted(), ["TraitB", "TraitC", "TraitDefault"])
                }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
    }

    /// `Root` reaches `Shared` before `Middle`, two levels further down, asks for the trait that
    /// guards `Guarded`. Loading the manifests must still reach `Guarded`.
    func testDependencyManifestsFollowNamedTraitRequestedDeeperInGraph() async throws {
        try await checkDependencyManifestsFollowTraitRequestedDeeperInGraph(
            sharedTraits: ["TraitA"],
            rootTraits: ["default"],
            middleTraits: ["TraitA"]
        )
    }

    /// As above, with `Root` disabling `Shared`'s defaults and `Middle` asking for them.
    func testDependencyManifestsFollowDefaultTraitsRequestedDeeperInGraph() async throws {
        try await checkDependencyManifestsFollowTraitRequestedDeeperInGraph(
            sharedTraits: [.init(name: "default", enabledTraits: ["TraitA"]), "TraitA"],
            rootTraits: [],
            middleTraits: ["default"]
        )
    }

    /// `Shared` is a top-level dependency that `Requester` asks for with `["default", "Logging"]`.
    /// Loading must settle when the walk reaches `Shared` through `Root` rather than as a
    /// top-level manifest. Issue #10955.
    func testDependencyManifestsSettleForRootDependencyAlsoRequestedWithDefaults() async throws {
        // Which top-level manifest the walk starts from follows Dictionary order, which differs per
        // instance; fresh workspaces cover the orders that reach `Shared` through `Root` first.
        for _ in 0..<20 {
            let workspace = try await MockWorkspace(
                sandbox: AbsolutePath("/tmp/ws/"),
                fileSystem: InMemoryFileSystem(),
                roots: [
                    MockPackage(
                        name: "Root",
                        targets: [
                            MockTarget(
                                name: "RootTarget",
                                dependencies: [
                                    .product(name: "RequesterProduct", package: "Requester"),
                                    .product(name: "SharedProduct", package: "Shared"),
                                ]
                            ),
                        ],
                        dependencies: [
                            .sourceControl(path: "./Requester", requirement: .upToNextMajor(from: "1.0.0")),
                            .sourceControl(path: "./Shared", requirement: .exact("1.0.0")),
                        ]
                    ),
                ],
                packages: [
                    MockPackage(
                        name: "Requester",
                        targets: [MockTarget(name: "RequesterTarget", dependencies: [.product(name: "SharedProduct", package: "Shared")])],
                        products: [MockProduct(name: "RequesterProduct", modules: ["RequesterTarget"])],
                        dependencies: [
                            .sourceControl(path: "./Shared", requirement: .exact("1.0.0"), traits: ["default", "Logging"]),
                        ],
                        versions: ["1.0.0"]
                    ),
                    MockPackage(
                        name: "Shared",
                        targets: [MockTarget(name: "SharedTarget")],
                        products: [MockProduct(name: "SharedProduct", modules: ["SharedTarget"])],
                        traits: [.init(name: "default", enabledTraits: ["JSON"]), "JSON", "Logging"],
                        versions: ["1.0.0"]
                    ),
                ]
            )

            // `swift build --product` passes the root's dependencies in like this, making them top-level.
            let deps: [MockDependency] = [
                .sourceControl(path: "./Requester", requirement: .upToNextMajor(from: "1.0.0")),
                .sourceControl(path: "./Shared", requirement: .exact("1.0.0")),
            ]

            try await workspace.checkPackageGraph(roots: ["Root"], deps: deps) { graph, diagnostics in
                PackageGraphTesterXCTest(graph) { result in
                    result.check(packages: "Root", "Requester", "Shared")
                    result.checkPackage("Shared") { package in
                        XCTAssertEqual(package.enabledTraits, ["JSON", "Logging"])
                    }
                }
                XCTAssertNoDiagnostics(diagnostics)
            }
        }
    }

    private func checkDependencyManifestsFollowTraitRequestedDeeperInGraph(
        sharedTraits: Set<TraitDescription>,
        rootTraits: Set<PackageDependency.Trait>,
        middleTraits: Set<PackageDependency.Trait>
    ) async throws {
        let workspace = try await MockWorkspace(
            sandbox: AbsolutePath("/tmp/ws/"),
            fileSystem: InMemoryFileSystem(),
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "SharedProduct", package: "Shared"),
                                .product(name: "OuterProduct", package: "Outer"),
                            ]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(path: "./Shared", requirement: .upToNextMajor(from: "1.0.0"), traits: rootTraits),
                        .sourceControl(path: "./Outer", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Outer",
                    targets: [MockTarget(name: "OuterTarget", dependencies: [.product(name: "MiddleProduct", package: "Middle")])],
                    products: [MockProduct(name: "OuterProduct", modules: ["OuterTarget"])],
                    dependencies: [.sourceControl(path: "./Middle", requirement: .upToNextMajor(from: "1.0.0"))],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Middle",
                    targets: [MockTarget(name: "MiddleTarget", dependencies: [.product(name: "SharedProduct", package: "Shared")])],
                    products: [MockProduct(name: "MiddleProduct", modules: ["MiddleTarget"])],
                    dependencies: [
                        .sourceControl(path: "./Shared", requirement: .upToNextMajor(from: "1.0.0"), traits: middleTraits),
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Shared",
                    targets: [
                        MockTarget(
                            name: "SharedTarget",
                            dependencies: [.product(name: "GuardedProduct", package: "Guarded", condition: .init(traits: ["TraitA"]))]
                        ),
                    ],
                    products: [MockProduct(name: "SharedProduct", modules: ["SharedTarget"])],
                    dependencies: [.sourceControl(path: "./Guarded", requirement: .upToNextMajor(from: "1.0.0"))],
                    traits: sharedTraits,
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Guarded",
                    targets: [MockTarget(name: "GuardedTarget")],
                    products: [MockProduct(name: "GuardedProduct", modules: ["GuardedTarget"])],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(packages: "Root", "Outer", "Middle", "Shared", "Guarded")
                result.checkPackage("Shared") { package in
                    XCTAssertEqual(package.enabledTraits, ["TraitA"])
                }
            }
            XCTAssertNoDiagnostics(diagnostics)
        }
    }

    func testDependencyTraitEnabledViaMultipleRoots() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "RemoteProduct", package: "RemoteWithTraits"),
                                .product(name: "SecondRootProduct", package: "SecondRoot")
                            ]
                        )
                    ],
                    dependencies: [
                        .fileSystem(path: "../SecondRoot"),
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: ["NotDefaultTrait"]),
                    ],
                ),
                MockPackage(
                    name: "SecondRoot",
                    targets: [
                        MockTarget(
                            name: "SecondRootTarget",
                            dependencies: [.product(name: "RemoteProduct", package: "RemoteWithTraits")]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "SecondRootProduct",
                            modules: ["SecondRootTarget"]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"))
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "RemoteWithTraits",
                    targets: [
                        MockTarget(
                            name: "RemoteTarget"
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "RemoteProduct",
                            modules: ["RemoteTarget"]
                        )
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["EnabledByDefault"]),
                        "EnabledByDefault",
                        "NotDefaultTrait"
                    ],
                    versions: ["1.0.0", "1.0.1", "2.0.0", "3.0.0"]
                )
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root", "SecondRoot"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                XCTAssertNoDiagnostics(diagnostics)
                result.checkPackage("RemoteWithTraits") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on RemoteWithTraits package.")
                        return
                    }

                    XCTAssertTrue(enabledTraits == ["EnabledByDefault", "NotDefaultTrait"])
                }
            }
        }
    }

    func testDependencyDefaultTraitsExplicitlyEnabled() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "RemoteProduct", package: "RemoteWithTraits"),
                                .product(name: "SecondRootProduct", package: "SecondRoot")
                            ]
                        )
                    ],
                    dependencies: [
                        .fileSystem(path: "../SecondRoot"),
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: ["default", "NotDefaultTrait"]),
                    ],
                ),
                MockPackage(
                    name: "SecondRoot",
                    targets: [
                        MockTarget(
                            name: "SecondRootTarget",
                            dependencies: [.product(name: "RemoteProduct", package: "RemoteWithTraits")]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "SecondRootProduct",
                            modules: ["SecondRootTarget"]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"))
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "RemoteWithTraits",
                    targets: [
                        MockTarget(
                            name: "RemoteTarget",
                            dependencies: [
                                .product(name: "Yaml", package: "Yams", condition: .init(traits: ["NotDefaultTrait"]))
                            ]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "RemoteProduct",
                            modules: ["RemoteTarget"]
                        )
                    ],
                    dependencies: [
                        .sourceControl(path: "./Yams", requirement: .range("1.0.0"..<"2.0.0"))
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["EnabledByDefault"]),
                        "EnabledByDefault",
                        "NotDefaultTrait"
                    ],
                    versions: ["1.0.0", "1.0.1", "2.0.0", "3.0.0"]
                ),
                MockPackage(
                    name: "Yams",
                    targets: [
                        MockTarget(
                            name: "YamlTarget",
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "Yaml",
                            modules: ["YamlTarget"]
                        )
                    ],
                    versions: ["1.0.0"]
                )
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root", "SecondRoot"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                XCTAssertNoDiagnostics(diagnostics)
                result.checkPackage("RemoteWithTraits") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on RemoteWithTraits package.")
                        return
                    }

                    XCTAssertTrue(enabledTraits == ["EnabledByDefault", "NotDefaultTrait"])
                }
            }
        }
    }

    /// Verifies that when one parent explicitly disables a dependency's default traits (`traits: []`)
    /// and another parent depends on the same package without specifying traits at all (an implicit
    /// request for defaults), the two coexist rather than the disabler winning outright: the
    /// default-setter's request is honored and the dependency's default traits are enabled.
    func testDependencyDisabledTraitsCoexistWithImplicitDefaultsAcrossRoots() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "RemoteProduct", package: "RemoteWithTraits"),
                                .product(name: "SecondRootProduct", package: "SecondRoot")
                            ]
                        )
                    ],
                    dependencies: [
                        .fileSystem(path: "../SecondRoot"),
                        // Root explicitly disables RemoteWithTraits' default traits.
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: []),
                    ],
                ),
                MockPackage(
                    name: "SecondRoot",
                    targets: [
                        MockTarget(
                            name: "SecondRootTarget",
                            dependencies: [.product(name: "RemoteProduct", package: "RemoteWithTraits")]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "SecondRootProduct",
                            modules: ["SecondRootTarget"]
                        )
                    ],
                    dependencies: [
                        // SecondRoot doesn't specify traits - implicit request for defaults.
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"))
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "RemoteWithTraits",
                    targets: [
                        MockTarget(
                            name: "RemoteTarget"
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "RemoteProduct",
                            modules: ["RemoteTarget"]
                        )
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["EnabledByDefault"]),
                        "EnabledByDefault",
                        "NotDefaultTrait"
                    ],
                    versions: ["1.0.0", "1.0.1", "2.0.0", "3.0.0"]
                )
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root", "SecondRoot"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                XCTAssertNoDiagnostics(diagnostics)
                result.checkPackage("RemoteWithTraits") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on RemoteWithTraits package.")
                        return
                    }

                    // SecondRoot's implicit default request is honored despite Root's disabler.
                    XCTAssertTrue(enabledTraits == ["EnabledByDefault"])
                }
            }
        }
    }

    /// Verifies that when one parent explicitly disables a dependency's default traits (`traits: []`)
    /// and another parent explicitly enables a specific non-default trait for the same dependency
    /// (`traits: ["NotDefaultTrait"]`, without naming `default`), the explicit named selection wins
    /// outright over the disabler - the dependency ends up with just that named trait, not `[]`.
    func testDependencyExplicitTraitsWinOverDisablerAcrossRoots() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "RemoteProduct", package: "RemoteWithTraits"),
                                .product(name: "SecondRootProduct", package: "SecondRoot")
                            ]
                        )
                    ],
                    dependencies: [
                        .fileSystem(path: "../SecondRoot"),
                        // Root explicitly disables RemoteWithTraits' default traits.
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: []),
                    ],
                ),
                MockPackage(
                    name: "SecondRoot",
                    targets: [
                        MockTarget(
                            name: "SecondRootTarget",
                            dependencies: [.product(name: "RemoteProduct", package: "RemoteWithTraits")]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "SecondRootProduct",
                            modules: ["SecondRootTarget"]
                        )
                    ],
                    dependencies: [
                        // SecondRoot explicitly enables a non-default trait, without naming "default".
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: ["NotDefaultTrait"])
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "RemoteWithTraits",
                    targets: [
                        MockTarget(
                            name: "RemoteTarget"
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "RemoteProduct",
                            modules: ["RemoteTarget"]
                        )
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["EnabledByDefault"]),
                        "EnabledByDefault",
                        "NotDefaultTrait"
                    ],
                    versions: ["1.0.0", "1.0.1", "2.0.0", "3.0.0"]
                )
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root", "SecondRoot"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                XCTAssertNoDiagnostics(diagnostics)
                result.checkPackage("RemoteWithTraits") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on RemoteWithTraits package.")
                        return
                    }

                    // SecondRoot's explicit named trait wins outright over Root's disabler;
                    // "EnabledByDefault" is absent since nobody requested defaults.
                    XCTAssertTrue(enabledTraits == ["NotDefaultTrait"])
                }
            }
        }
    }

    /// Extends the previous test with a third parent: one parent disables a dependency's default
    /// traits (`traits: []`), another explicitly enables a non-default trait (`traits:
    /// ["NotDefaultTrait"]`), and a third depends on the same package without specifying traits at
    /// all (an implicit request for defaults). The explicit named trait still wins outright over the
    /// disabler, and the implicit default request unions in on top of it - all three signals combine
    /// to enable both `NotDefaultTrait` and the dependency's default traits.
    func testDependencyExplicitTraitsCoexistWithDisablerAndImplicitDefaultsAcrossRoots() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "RemoteProduct", package: "RemoteWithTraits"),
                                .product(name: "SecondRootProduct", package: "SecondRoot"),
                                .product(name: "ThirdRootProduct", package: "ThirdRoot")
                            ]
                        )
                    ],
                    dependencies: [
                        .fileSystem(path: "../SecondRoot"),
                        .fileSystem(path: "../ThirdRoot"),
                        // Root explicitly disables RemoteWithTraits' default traits.
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: []),
                    ],
                ),
                MockPackage(
                    name: "SecondRoot",
                    targets: [
                        MockTarget(
                            name: "SecondRootTarget",
                            dependencies: [.product(name: "RemoteProduct", package: "RemoteWithTraits")]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "SecondRootProduct",
                            modules: ["SecondRootTarget"]
                        )
                    ],
                    dependencies: [
                        // SecondRoot explicitly enables a non-default trait, without naming "default".
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"), traits: ["NotDefaultTrait"])
                    ]
                ),
                MockPackage(
                    name: "ThirdRoot",
                    targets: [
                        MockTarget(
                            name: "ThirdRootTarget",
                            dependencies: [.product(name: "RemoteProduct", package: "RemoteWithTraits")]
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "ThirdRootProduct",
                            modules: ["ThirdRootTarget"]
                        )
                    ],
                    dependencies: [
                        // ThirdRoot doesn't specify traits - implicit request for defaults.
                        .sourceControl(path: "./RemoteWithTraits", requirement: .range("1.0.0"..<"3.0.0"))
                    ]
                )
            ],
            packages: [
                MockPackage(
                    name: "RemoteWithTraits",
                    targets: [
                        MockTarget(
                            name: "RemoteTarget"
                        )
                    ],
                    products: [
                        MockProduct(
                            name: "RemoteProduct",
                            modules: ["RemoteTarget"]
                        )
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["EnabledByDefault"]),
                        "EnabledByDefault",
                        "NotDefaultTrait"
                    ],
                    versions: ["1.0.0", "1.0.1", "2.0.0", "3.0.0"]
                )
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root", "SecondRoot", "ThirdRoot"]) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                XCTAssertNoDiagnostics(diagnostics)
                result.checkPackage("RemoteWithTraits") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No enabled traits on RemoteWithTraits package.")
                        return
                    }

                    // SecondRoot's explicit named trait wins outright over Root's disabler, and
                    // ThirdRoot's implicit default request unions "EnabledByDefault" on top of it.
                    XCTAssertTrue(enabledTraits == ["NotDefaultTrait", "EnabledByDefault"])
                }
            }
        }
    }

    /// Reproduces a scenario where two root packages both depend on the same intermediary package
    /// (`Configuration`): the package being built (`Dependent`) explicitly enables `["default", "YAMLSupport"]`
    /// on it, while a sibling root (`Dependency`) declares it with no `traits:` at all (implicit defaults).
    /// `Configuration`'s own dependency on `Yams` is guarded by the `YAMLSupport` trait and has no
    /// `traits:` parameter of its own - `Yams` must still be resolved and fetched.
    func testTraitGuardedTransitiveDependency_MultipleRootsWithImplicitDefaults() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Dependent",
                    targets: [
                        MockTarget(
                            name: "DependentTarget",
                            dependencies: [
                                .product(name: "Configuration", package: "Configuration"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "DependentProduct", modules: ["DependentTarget"]),
                    ],
                    dependencies: [
                        .sourceControl(
                            path: "./Configuration",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["default", "YAMLSupport"]
                        ),
                    ]
                ),
                MockPackage(
                    name: "Dependency",
                    targets: [
                        MockTarget(
                            name: "DependencyTarget",
                            dependencies: [
                                .product(name: "Configuration", package: "Configuration"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "DependencyProduct", modules: ["DependencyTarget"]),
                    ],
                    dependencies: [
                        // No `traits:` specified - implicit defaults for Configuration.
                        .sourceControl(path: "./Configuration", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "Configuration",
                    targets: [
                        MockTarget(
                            name: "ConfigurationTarget",
                            dependencies: [
                                .product(
                                    name: "Yams",
                                    package: "Yams",
                                    condition: .init(traits: ["YAMLSupport"])
                                ),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "Configuration", modules: ["ConfigurationTarget"]),
                    ],
                    dependencies: [
                        // Deliberately no `traits:` here - mirrors swift-configuration's real
                        // dependency on Yams, which has no explicit trait selection.
                        .sourceControl(path: "./Yams", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["DefaultTrait"]),
                        "DefaultTrait",
                        "YAMLSupport",
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "Yams",
                    targets: [
                        MockTarget(name: "YamsTarget"),
                    ],
                    products: [
                        MockProduct(name: "Yams", modules: ["YamsTarget"]),
                    ],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Dependent", "Dependency"]) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Dependent", "Dependency")
                result.check(packages: "Dependent", "Dependency", "Configuration", "Yams")
                result.check(modules: "DependentTarget", "DependencyTarget", "ConfigurationTarget", "YamsTarget")
                result.checkPackage("Configuration") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("Expected DefaultTrait, YAMLSupport traits to be enabled on package Configuration.")
                        return
                    }

                    XCTAssertEqual(enabledTraits, ["DefaultTrait", "YAMLSupport"])
                }
            }
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "configuration", at: .checkout(.version("1.0.0")))
            result.check(dependency: "yams", at: .checkout(.version("1.0.0")))
        }
    }

    /// Two siblings depend on the same shared package with different trait requests, decided at
    /// different points during resolution rather than both being known upfront - unlike the
    /// root-level case, nothing guarantees every parent's request is known before the shared
    /// dependency itself is decided.
    func testTraitGuardedTransitiveDependency_enabledTraitsAtDifferentLevels() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "SiblingAProduct", package: "SiblingA"),
                                .product(name: "SiblingBProduct", package: "SiblingB"),
                            ]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(path: "./SiblingA", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./SiblingB", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "SiblingA",
                    targets: [
                        MockTarget(
                            name: "SiblingATarget",
                            dependencies: [
                                .product(name: "SharedProduct", package: "SharedDependency"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "SiblingAProduct", modules: ["SiblingATarget"]),
                    ],
                    dependencies: [
                        // No `traits:` specified - implicit defaults for SharedDependency.
                        .sourceControl(path: "./SharedDependency", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "SiblingB",
                    targets: [
                        MockTarget(
                            name: "SiblingBTarget",
                            dependencies: [
                                .product(name: "SharedProduct", package: "SharedDependency"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "SiblingBProduct", modules: ["SiblingBTarget"]),
                    ],
                    dependencies: [
                        .sourceControl(
                            path: "./SharedDependency",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["default", "FeatureX"]
                        ),
                    ],
                    versions: ["1.0.0", "1.2.0"]
                ),
                MockPackage(
                    name: "SharedDependency",
                    targets: [
                        MockTarget(
                            name: "SharedTarget",
                            dependencies: [
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedLeaf",
                                    condition: .init(traits: ["FeatureX"])
                                ),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "SharedProduct", modules: ["SharedTarget"]),
                    ],
                    dependencies: [
                        // Deliberately no `traits:` here
                        .sourceControl(path: "./GuardedLeaf", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["DefaultTrait"]),
                        "DefaultTrait",
                        "FeatureX",
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "GuardedLeaf",
                    targets: [
                        MockTarget(name: "GuardedLeafTarget"),
                    ],
                    products: [
                        MockProduct(name: "GuardedProduct", modules: ["GuardedLeafTarget"]),
                    ],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"]) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "SiblingA", "SiblingB", "SharedDependency", "GuardedLeaf")
                result.check(modules: "RootTarget", "SiblingATarget", "SiblingBTarget", "SharedTarget", "GuardedLeafTarget")
                result.checkPackage("SharedDependency") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("Expected enabled traits for package SharedDependency.")
                        return
                    }

                    XCTAssertEqual(enabledTraits, ["DefaultTrait", "FeatureX"])
                }
            }
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "shareddependency", at: .checkout(.version("1.0.0")))
            result.check(dependency: "guardedleaf", at: .checkout(.version("1.0.0")))
        }
    }

    /// Same shape as the test above, but the guarding trait is never requested directly.
    /// `SiblingB` only asks for `FeatureX`, and `SharedDependency`'s own trait declarations
    /// should recursively unfurl into the trait that actually guards `GuardedLeaf`.
    func testTraitGuardedTransitiveDependency_TransitivelyEnabledTraits_enabledTraitsAtDifferentLevels() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [
                                .product(name: "SiblingAProduct", package: "SiblingA"),
                                .product(name: "SiblingBProduct", package: "SiblingB"),
                            ]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(path: "./SiblingA", requirement: .upToNextMajor(from: "1.0.0")),
                        .sourceControl(path: "./SiblingB", requirement: .upToNextMajor(from: "1.0.0")),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "SiblingA",
                    targets: [
                        MockTarget(
                            name: "SiblingATarget",
                            dependencies: [
                                .product(name: "SharedProduct", package: "SharedDependency"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "SiblingAProduct", modules: ["SiblingATarget"]),
                    ],
                    dependencies: [
                        // No `traits:` specified - implicit defaults for SharedDependency.
                        .sourceControl(path: "./SharedDependency", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "SiblingB",
                    targets: [
                        MockTarget(
                            name: "SiblingBTarget",
                            dependencies: [
                                .product(name: "SharedProduct", package: "SharedDependency"),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "SiblingBProduct", modules: ["SiblingBTarget"]),
                    ],
                    dependencies: [
                        // Only ever requests defaults and `FeatureX` directly
                        .sourceControl(
                            path: "./SharedDependency",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["default", "FeatureX"]
                        ),
                    ],
                    versions: ["1.0.0", "1.2.0"]
                ),
                MockPackage(
                    name: "SharedDependency",
                    targets: [
                        MockTarget(
                            name: "SharedTarget",
                            dependencies: [
                                // Guarded by `FeatureXImpl`, not `FeatureX` - only reachable via
                                // `FeatureX`'s recursive `enabledTraits` unfurling below.
                                .product(
                                    name: "GuardedProduct",
                                    package: "GuardedLeaf",
                                    condition: .init(traits: ["FeatureXImpl"])
                                ),
                            ]
                        ),
                    ],
                    products: [
                        MockProduct(name: "SharedProduct", modules: ["SharedTarget"]),
                    ],
                    dependencies: [
                        // Deliberately no `traits:` here
                        .sourceControl(path: "./GuardedLeaf", requirement: .upToNextMajor(from: "1.0.0")),
                    ],
                    traits: [
                        .init(name: "default", enabledTraits: ["Surprise"]),
                        // `FeatureX` recursively enables `FeatureXImpl` - `SiblingB` never asks
                        // for `FeatureXImpl` by name.
                        "Surprise",
                        .init(name: "FeatureX", enabledTraits: ["FeatureXImpl"]),
                        .init(name: "FeatureXImpl", enabledTraits: ["LastTrait"]),
                        "LastTrait"
                    ],
                    versions: ["1.0.0"]
                ),
                MockPackage(
                    name: "GuardedLeaf",
                    targets: [
                        MockTarget(name: "GuardedLeafTarget"),
                    ],
                    products: [
                        MockProduct(name: "GuardedProduct", modules: ["GuardedLeafTarget"]),
                    ],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"]) { graph, diagnostics in
            XCTAssertNoDiagnostics(diagnostics)
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "SiblingA", "SiblingB", "SharedDependency", "GuardedLeaf")
                result.check(modules: "RootTarget", "SiblingATarget", "SiblingBTarget", "SharedTarget", "GuardedLeafTarget")
                result.checkPackage("SharedDependency") { package in
                    guard let enabledTraits = package.enabledTraits else {
                        XCTFail("No traits enabled on SharedDependency -- expected to find FeatureX, FeatureXImpl, and LastTrait.")
                        return
                    }

                    XCTAssertEqual(enabledTraits, ["FeatureX", "FeatureXImpl", "LastTrait", "Surprise"])
                }
            }
        }
        await workspace.checkManagedDependencies { result in
            result.check(dependency: "shareddependency", at: .checkout(.version("1.0.0")))
            result.check(dependency: "guardedleaf", at: .checkout(.version("1.0.0")))
        }
    }

    /// A dependency that declared a trait in one version and declares none in the next.
    func testDependencyDropsTraitsInNewVersion_WarnsOnUpdate() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "TraitfulProduct", package: "TraitfulPackage")]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(
                            path: "./TraitfulPackage",
                            requirement: .range("1.0.0" ..< "3.0.0"),
                            traits: ["Logging"]
                        ),
                    ]
                ),
            ],
            packages: [
                // Declares the trait the root asks for.
                MockPackage(
                    name: "TraitfulPackage",
                    targets: [MockTarget(name: "TraitfulTarget")],
                    products: [MockProduct(name: "TraitfulProduct", modules: ["TraitfulTarget"])],
                    traits: ["Logging"],
                    versions: ["1.0.0", "1.0.1"]
                ),
                // Same package, next major, with the trait removed.
                MockPackage(
                    name: "TraitfulPackage",
                    targets: [MockTarget(name: "TraitfulTarget")],
                    products: [MockProduct(name: "TraitfulProduct", modules: ["TraitfulTarget"])],
                    versions: ["2.0.0"]
                ),
            ]
        )

        // Hold the first resolution at 1.x, where the root's request is still honourable.
        let deps: [MockDependency] = [
            .sourceControl(path: "./TraitfulPackage", requirement: .upToNextMajor(from: "1.0.0")),
        ]

        try await workspace.checkPackageGraph(roots: ["Root"], deps: deps) { graph, diagnostics in
            PackageGraphTesterXCTest(graph) { result in
                result.check(roots: "Root")
                result.check(packages: "Root", "TraitfulPackage")
            }
            XCTAssertNoDiagnostics(diagnostics)
        }

        await workspace.checkManagedDependencies { result in
            result.check(dependency: "traitfulpackage", at: .checkout(.version("1.0.1")))
        }

        // Updating moves to 2.0.0, which declares no traits at all.
        try await workspace.checkUpdate(roots: ["Root"]) { diagnostics in
            testDiagnostics(diagnostics) { result in
                result.check(
                    diagnostic: .contains(
                        "Package 'root' (Root) enables traits [Logging] on package 'traitfulpackage' (TraitfulPackage) that declares no traits. The package will be built with its default traits."
                    ),
                    severity: .warning
                )
            }
        }

        await workspace.checkManagedDependencies { result in
            result.check(dependency: "traitfulpackage", at: .checkout(.version("2.0.0")))
        }
    }

    /// Disabling a traitless package's defaults is a hard error.
    func testDependencyWithoutTraits_ParentDisablesDefaults_IsError() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "TraitlessProduct", package: "TraitlessPackage")]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(
                            path: "./TraitlessPackage",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: []
                        ),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "TraitlessPackage",
                    targets: [MockTarget(name: "TraitlessTarget")],
                    products: [MockProduct(name: "TraitlessProduct", modules: ["TraitlessTarget"])],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraphFailure(roots: ["Root"], deps: []) { diagnostics in
            testDiagnostics(diagnostics) { result in
                result.check(
                    diagnostic: .contains("Disabled default traits by package 'root' (Root) on package 'traitlesspackage' (TraitlessPackage) that declares no traits."),
                    severity: .error
                )
            }
        }
    }

    /// The fallback warning is suppressed per package so a single resolution doesn't repeat it on every
    /// manifest-loading pass. That suppression must not outlive the resolution. This ensures a `Workspace`
    /// can be reused across resolutions.
    func testDependencyWithoutTraits_WarnsOnEveryResolution() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "TraitlessProduct", package: "TraitlessPackage")]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(
                            path: "./TraitlessPackage",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["Logging"]
                        ),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "TraitlessPackage",
                    targets: [MockTarget(name: "TraitlessTarget")],
                    products: [MockProduct(name: "TraitlessProduct", modules: ["TraitlessTarget"])],
                    versions: ["1.0.0"]
                ),
            ]
        )

        for _ in 0 ..< 2 {
            try await workspace.checkPackageGraph(roots: ["Root"], deps: []) { graph, diagnostics in
                PackageGraphTesterXCTest(graph) { result in
                    result.check(packages: "Root", "TraitlessPackage")
                }
                testDiagnostics(diagnostics) { result in
                    result.check(
                        diagnostic: .contains(
                            "on package 'traitlesspackage' (TraitlessPackage) that declares no traits. The package will be built with its default traits."
                        ),
                        severity: .warning
                    )
                }
            }
        }
    }

    /// A traitless package must be built with its default traits, not with the traits that were requested
    /// of it. The warning alone isn't enough: the request has to be cleared out of the enabled traits map,
    /// which unions its writes and would otherwise carry the request through to the graph.
    func testDependencyWithoutTraits_ResolvesToDefaultTraits() async throws {
        let sandbox = AbsolutePath("/tmp/ws/")
        let fs = InMemoryFileSystem()

        let workspace = try await MockWorkspace(
            sandbox: sandbox,
            fileSystem: fs,
            roots: [
                MockPackage(
                    name: "Root",
                    targets: [
                        MockTarget(
                            name: "RootTarget",
                            dependencies: [.product(name: "TraitlessProduct", package: "TraitlessPackage")]
                        ),
                    ],
                    dependencies: [
                        .sourceControl(
                            path: "./TraitlessPackage",
                            requirement: .upToNextMajor(from: "1.0.0"),
                            traits: ["Logging"]
                        ),
                    ]
                ),
            ],
            packages: [
                MockPackage(
                    name: "TraitlessPackage",
                    targets: [MockTarget(name: "TraitlessTarget")],
                    products: [MockProduct(name: "TraitlessProduct", modules: ["TraitlessTarget"])],
                    versions: ["1.0.0"]
                ),
            ]
        )

        try await workspace.checkPackageGraph(roots: ["Root"], deps: []) { graph, _ in
            let traitlessPackage = graph.packages.first { $0.identity == .plain("traitlesspackage") }
            XCTAssertEqual(traitlessPackage?.enabledTraits, ["default"])
        }
    }
}
