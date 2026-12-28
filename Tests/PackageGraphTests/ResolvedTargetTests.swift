//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import XCTest

import Basics
@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly)
@testable import PackageGraph
@testable import PackageModel
import _InternalTestSupport

private func XCTAssertEqualTargetIDs(
    _ lhs: [ResolvedModule],
    _ rhs: [ResolvedModule],
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertEqual(lhs.map(\.id), rhs.map(\.id), file: file, line: line)
}

final class ResolvedModuleDependencyTests: XCTestCase {
    func test1() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t3 = ResolvedModule.mock(packageIdentity: "pkg", name: "t3", deps: t2)

        XCTAssertEqualTargetIDs(try t3.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t2.recursiveModuleDependencies(), [t1])
    }

    func test2() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t3 = ResolvedModule.mock(packageIdentity: "pkg", name: "t3", deps: t2, t1)
        let t4 = ResolvedModule.mock(packageIdentity: "pkg", name: "t4", deps: t2, t3, t1)

        XCTAssertEqualTargetIDs(try t4.recursiveModuleDependencies(), [t3, t2, t1])
        XCTAssertEqualTargetIDs(try t3.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t2.recursiveModuleDependencies(), [t1])
    }

    func test3() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t3 = ResolvedModule.mock(packageIdentity: "pkg", name: "t3", deps: t2, t1)
        let t4 = ResolvedModule.mock(packageIdentity: "pkg", name: "t4", deps: t1, t2, t3)

        XCTAssertEqualTargetIDs(try t4.recursiveModuleDependencies(), [t3, t2, t1])
        XCTAssertEqualTargetIDs(try t3.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t2.recursiveModuleDependencies(), [t1])
    }

    func test4() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t3 = ResolvedModule.mock(packageIdentity: "pkg", name: "t3", deps: t2)
        let t4 = ResolvedModule.mock(packageIdentity: "pkg", name: "t4", deps: t3)

        XCTAssertEqualTargetIDs(try t4.recursiveModuleDependencies(), [t3, t2, t1])
        XCTAssertEqualTargetIDs(try t3.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t2.recursiveModuleDependencies(), [t1])
    }

    func test5() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t3 = ResolvedModule.mock(packageIdentity: "pkg", name: "t3", deps: t2)
        let t4 = ResolvedModule.mock(packageIdentity: "pkg", name: "t4", deps: t3)
        let t5 = ResolvedModule.mock(packageIdentity: "pkg", name: "t5", deps: t2)
        let t6 = ResolvedModule.mock(packageIdentity: "pkg", name: "t6", deps: t5, t4)

        // precise order is not important, but it is important that the following are true
        let t6rd = try t6.recursiveModuleDependencies().map(\.id)
        XCTAssertEqual(t6rd.firstIndex(of: t3.id)!, t6rd.index(after: t6rd.firstIndex(of: t4.id)!))
        XCTAssert(t6rd.firstIndex(of: t5.id)! < t6rd.firstIndex(of: t2.id)!)
        XCTAssert(t6rd.firstIndex(of: t5.id)! < t6rd.firstIndex(of: t1.id)!)
        XCTAssert(t6rd.firstIndex(of: t2.id)! < t6rd.firstIndex(of: t1.id)!)
        XCTAssert(t6rd.firstIndex(of: t3.id)! < t6rd.firstIndex(of: t2.id)!)

        XCTAssertEqualTargetIDs(try t5.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t4.recursiveModuleDependencies(), [t3, t2, t1])
        XCTAssertEqualTargetIDs(try t3.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t2.recursiveModuleDependencies(), [t1])
    }

    func test6() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t3 = ResolvedModule.mock(packageIdentity: "pkg", name: "t3", deps: t2)
        let t4 = ResolvedModule.mock(packageIdentity: "pkg", name: "t4", deps: t3)
        let t5 = ResolvedModule.mock(packageIdentity: "pkg", name: "t5", deps: t2)
        let t6 = ResolvedModule.mock(
            packageIdentity: "pkg",
            name: "t6",
            deps: t4,
            t5
        ) // same as above, but these two swapped

        // precise order is not important, but it is important that the following are true
        let t6rd = try t6.recursiveModuleDependencies().map(\.id)
        XCTAssertEqual(t6rd.firstIndex(of: t3.id)!, t6rd.index(after: t6rd.firstIndex(of: t4.id)!))
        XCTAssert(t6rd.firstIndex(of: t5.id)! < t6rd.firstIndex(of: t2.id)!)
        XCTAssert(t6rd.firstIndex(of: t5.id)! < t6rd.firstIndex(of: t1.id)!)
        XCTAssert(t6rd.firstIndex(of: t2.id)! < t6rd.firstIndex(of: t1.id)!)
        XCTAssert(t6rd.firstIndex(of: t3.id)! < t6rd.firstIndex(of: t2.id)!)

        XCTAssertEqualTargetIDs(try t5.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t4.recursiveModuleDependencies(), [t3, t2, t1])
        XCTAssertEqualTargetIDs(try t3.recursiveModuleDependencies(), [t2, t1])
        XCTAssertEqualTargetIDs(try t2.recursiveModuleDependencies(), [t1])
    }

    func testConditions() throws {
        let t1 = ResolvedModule.mock(packageIdentity: "pkg", name: "t1")
        let t2 = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t2NoConditions = ResolvedModule.mock(packageIdentity: "pkg", name: "t2", deps: t1)
        let t2WithConditions = ResolvedModule.mock(
            packageIdentity: "pkg",
            name: "t2",
            deps: t1,
            conditions: [.init(platforms: [.linux])]
        )

        // FIXME: we should test for actual `t2` and `t2NoConditions` equality, but `SwiftTarget` is a reference type,
        // which currently breaks this test, and it shouldn't
        XCTAssertEqual(t2.dependencies, t2NoConditions.dependencies)
        XCTAssertEqual(t2.dependencies, t2WithConditions.dependencies)
    }
}

final class BuildToolPluginUsageTests: XCTestCase {
    func testConditionsOfPluginUsages() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Pkg/Sources/Foo/foo.swift",
            "/Pkg/Plugins/Gen/plugin.swift",
            "/Pkg/Plugins/Other/plugin.swift",
            "/Pkg/Plugins/Third/plugin.swift"
        )
        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fs,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "Pkg",
                    path: "/Pkg",
                    toolsVersion: .vNext,
                    targets: [
                        TargetDescription(
                            name: "Foo",
                            pluginUsages: [
                                .plugin(name: "Gen", package: nil, condition: .init(platformNames: ["ios"])),
                                .plugin(name: "Other", package: nil),
                                .plugin(name: "Gen", package: nil, condition: .init(platformNames: ["linux"])),
                                .plugin(name: "Third", package: nil, condition: .init(platformNames: ["macos"])),
                                .plugin(name: "Third", package: nil),
                            ]
                        ),
                        TargetDescription(name: "Gen", type: .plugin, pluginCapability: .buildTool),
                        TargetDescription(name: "Other", type: .plugin, pluginCapability: .buildTool),
                        TargetDescription(name: "Third", type: .plugin, pluginCapability: .buildTool),
                    ]
                ),
            ],
            observabilityScope: observability.topScope
        )
        // The package manager warns about the duplicate usages, but it keeps both of them.
        XCTAssertEqual(observability.diagnostics.map(\.message).sorted(), [
            "invalid duplicate target dependency declaration 'Gen' in target 'Foo' from package 'pkg'",
            "invalid duplicate target dependency declaration 'Third' in target 'Foo' from package 'pkg'",
        ])

        let foo = try XCTUnwrap(graph.allModules.first { $0.name == "Foo" })
        let usages = foo.buildToolPluginUsages
        // The package manager calls each plugin one time, in the order of its first usage.
        XCTAssertEqual(usages.map(\.plugin.name), ["Gen", "Other", "Third"])

        // The commands of a plugin apply if the conditions of one of its usages match.
        let gen = usages[0]
        XCTAssertTrue(gen.commandsApply(to: .init(platform: .iOS)))
        XCTAssertTrue(gen.commandsApply(to: .init(platform: .linux)))
        XCTAssertFalse(gen.commandsApply(to: .init(platform: .macOS)))
        XCTAssertTrue(gen.hasConditionalCommands)
        XCTAssertEqual(gen.commandConditions, [[.init(platforms: [.iOS])], [.init(platforms: [.linux])]])

        let other = usages[1]
        XCTAssertTrue(other.commandsApply(to: .init(platform: .macOS)))
        XCTAssertFalse(other.hasConditionalCommands)
        XCTAssertEqual(other.commandConditions, [])

        // One usage without a condition makes the commands apply to all builds.
        let third = usages[2]
        XCTAssertTrue(third.commandsApply(to: .init(platform: .linux)))
        XCTAssertFalse(third.hasConditionalCommands)
        XCTAssertEqual(third.commandConditions, [])
    }
}
