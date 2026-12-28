//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//
import Foundation
import Basics
import PackageLoading
import PackageModel
import _InternalTestSupport
import Testing

/// Tests for the handling of source layout conventions.
@Suite(
    .tags(
        .TestSize.medium
    )
)
struct PackageBuilderTests {
    @Test
    func testDotFilesAreIgnored() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/.Bar.swift",
            "/Sources/foo/Foo.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            path: .root,
            targets: [
                try TargetDescription(name: "foo"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(c99name: "foo", type: .library)
                module.checkSources(root: "/Sources/foo", paths: "Foo.swift")
            }
        }
    }

    @Test
    func testXCPrivacyIgnored() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/PrivacyInfo.xcprivacy",
            "/Sources/foo/Foo.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            path: .root,
            targets: [
                try TargetDescription(name: "foo"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(c99name: "foo", type: .library)
                module.checkSources(root: "/Sources/foo", paths: "Foo.swift")
                module.checkResources(resources: [])
            }
        }
    }

    @Test
    func testMixedSources() throws {
        let foo: AbsolutePath = "/Sources/foo"

        let fs = InMemoryFileSystem(emptyFiles:
            foo.appending(components: "Foo.swift").pathString,
            foo.appending(components: "CFoo.c").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            path: .root,
            toolsVersion: try #require(ToolsVersion(string: "6.5.0")),
            targets: [
                try TargetDescription(name: "foo"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            // Mixed language targets no long raise an error at package load time.
            // The Native build system will error instead as it's the only one that doesn't support it.
            diagnostics.checkIsEmpty()
            try package.checkModule("foo") { module in
                module.check(c99name: "foo")
                module.checkSources(paths:
                    "Foo.swift",
                    "CFoo.c"
                )
                module.checkResources(resources: [])
            }
        }
    }

    @Test
    func testMixedSourcesDisabled() throws {
        let foo: AbsolutePath = "/Sources/foo"

        let fs = InMemoryFileSystem(emptyFiles:
            foo.appending(components: "Foo.swift").pathString,
            foo.appending(components: "CFoo.c").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            path: .root,
            targets: [
                try TargetDescription(name: "foo"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(diagnostic: "target at '\(foo)' contains mixed language source files; mixed language targets require a tools version of 6.5 or later", severity: .error)
        }
    }

    @Test
    func testBrokenSymlink() throws {
        try testWithTemporaryDirectory { path in
            let fs = localFileSystem

            let sources = path.appending(components: "Sources", "foo")
            try fs.createDirectory(sources, recursive: true)
            try fs.writeFileContents(sources.appending(components: "foo.swift"), bytes: "")

            // Create a stray symlink in sources.
            let linkDestPath = path.appending(components: "link.swift")
            let linkPath = sources.appending(components: "link.swift")
            try fs.writeFileContents(linkDestPath, bytes: "")
            try fs.createSymbolicLink(linkPath, pointingAt: linkDestPath, relative: false)
            try fs.removeFileTree(linkDestPath)

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                path: path,
                targets: [
                    try TargetDescription(name: "foo"),
                ]
            )

            try PackageBuilderTester(manifest, path: path, in: fs) { package, diagnostics in
                diagnostics.check(
                    diagnostic: "ignoring broken symlink \(linkPath)",
                    severity: .warning
                )
                try package.checkModule("foo")
            }
        }
    }

    @Test
    func testSymlinkedSourcesDirectory() throws {
        try testWithTemporaryDirectory { path in
            let fs = localFileSystem

            let sources = path.appending(components: "Sources")
            let foo = sources.appending(components: "foo")
            let bar = sources.appending(components: "bar")
            try fs.createDirectory(foo, recursive: true)
            try fs.writeFileContents(foo.appending(components: "foo.swift"), bytes: "")

            // Create a symlink to foo.
            try fs.createSymbolicLink(bar, pointingAt: foo, relative: false)

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "bar"),
                ]
            )

            try PackageBuilderTester(manifest, path: path, in: fs) { package, _ in
                try package.checkModule("bar")
            }
        }
    }

    @Test
    func testCInTests() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/MyPackage/main.swift",
            "/Tests/MyPackageTests/abc.c")

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            targets: [
                try TargetDescription(name: "MyPackage"),
                try TargetDescription(name: "MyPackageTests", dependencies: ["MyPackage"], type: .test),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("MyPackage") { module in
                module.check(type: .executable)
                module.checkSources(root: "/Sources/MyPackage", paths: "main.swift")
            }

            try package.checkModule("MyPackageTests") { module in
                module.check(type: .test)
                module.checkSources(root: "/Tests/MyPackageTests", paths: "abc.c")
            }

            package.checkProduct("MyPackage") { _ in }

            #if os(Linux)
            diagnostics.check(
                diagnostic: "ignoring target 'MyPackageTests' in package '\(package.packageIdentity)'; C language in tests is not yet supported",
                severity: .warning
            )
            #elseif os(macOS) || os(Android) || os(Windows) || os(FreeBSD)
            package.checkProduct("MyPackagePackageTests") { _ in }
            #endif
        }
    }

    @Test
    func testValidSources() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/pkg/main.swift",
            "/Sources/pkg/noExtension",
            "/Sources/pkg/Package.swift",
            "/.git/anchor",
            "/.xcodeproj/anchor",
            "/.playground/anchor",
            "/Package.swift",
            "/Packages/MyPackage/main.c")

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(name: "pkg"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("pkg") { module in
                module.check(type: .executable)
                module.checkSources(root: "/Sources/pkg", paths: "main.swift", "Package.swift")
            }
            package.checkProduct("pkg") { _ in }
        }
    }

    @Test
    func testVersionSpecificManifests() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Package.swift",
            "/Package@swift-999.swift",
            "/Sources/Foo/Package.swift",
            "/Sources/Foo/Package@swift-1.swift")

        let name = "Foo"
        let manifest = Manifest.createRootManifest(
            displayName: name,
            targets: [
                try TargetDescription(name: name),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule(name) { module in
                module.check(c99name: name, type: .library)
                module.checkSources(root: "/Sources/Foo", paths: "Package.swift", "Package@swift-1.swift")
            }
        }
    }

    @Test
    func testModuleMapLayout() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/clib/include/module.modulemap",
            "/Sources/clib/include/clib.h",
            "/Sources/clib/clib.c"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            targets: [
                try TargetDescription(name: "clib"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("clib") { module in
                module.check(c99name: "clib", type: .library)
                module.checkSources(root: "/Sources/clib", paths: "clib.c")
                module.check(moduleMapType: .custom("/Sources/clib/include/module.modulemap"))
            }
        }
    }

    @Test
    func testPublicIncludeDirMixedWithSources() throws {
        let Sources: AbsolutePath = "/Sources"

        let fs = InMemoryFileSystem(emptyFiles:
            Sources.appending(components: "clib", "nested", "nested.h").pathString,
            Sources.appending(components: "clib", "nested", "nested.c").pathString,
            Sources.appending(components: "clib", "clib.h").pathString,
            Sources.appending(components: "clib", "clib.c").pathString,
            Sources.appending(components: "clib", "clib2.h").pathString,
            Sources.appending(components: "clib", "clib2.c").pathString,
            "/done"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            targets: [
                try TargetDescription(
                    name: "clib",
                    path: "Sources",
                    sources: ["clib", "clib"],
                    publicHeadersPath: "."
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diags in
            diags.check(
                diagnostic: "found duplicate sources declaration in the package manifest: \(Sources.appending(components: "clib"))",
                severity: .warning
            )
            try package.checkModule("clib") { module in
                module.check(c99name: "clib", type: .library)
                module.checkSources(root: Sources.pathString, paths: RelativePath("clib").appending(components: "clib.c").pathString, RelativePath("clib").appending(components: "clib2.c").pathString, RelativePath("clib").appending(components: "nested", "nested.c").pathString)
                module.check(moduleMapType: .umbrellaHeader(Sources.appending(components: "clib", "clib.h")))
            }
        }
    }

    @Test
    func testDeclaredSourcesWithDot() throws {
        let swiftLib: RelativePath = RelativePath("swift.lib")

        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/swift.lib/foo.swift",
            "/Sources/swiftlib1/swift.lib/foo.swift",
            "/Sources/swiftlib2/swift.lib/foo.swift",
            "/Sources/swiftlib3/swift.lib/foo.swift",
            "/Sources/swiftlib3/swift.lib/foo.bar/bar.swift",
            "/done"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            targets: [
                try TargetDescription(
                    name: "swift.lib"
                ),
                try TargetDescription(
                    name: "swiftlib1",
                    path: "Sources/swiftlib1",
                    sources: [swiftLib.pathString]
                ),
                try TargetDescription(
                    name: "swiftlib2",
                    path: "Sources/swiftlib2/swift.lib"
                ),
                try TargetDescription(
                    name: "swiftlib3",
                    path: "Sources/swiftlib3/swift.lib"
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { result, _ in
            try result.checkModule("swift.lib") { module in
                module.checkSources(sources: ["foo.swift"])
            }
            try result.checkModule("swiftlib1") { module in
                module.checkSources(sources: [swiftLib.appending(components: "foo.swift").pathString])
            }
            try result.checkModule("swiftlib2") { module in
                module.checkSources(sources: ["foo.swift"])
            }
            try result.checkModule("swiftlib3") { module in
                module.checkSources(sources: [RelativePath("foo.bar").appending(components: "bar.swift").pathString, "foo.swift"])
            }
        }
    }

    @Test
    func testOverlappingDeclaredSources() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/clib/subfolder/foo.h",
            "/Sources/clib/subfolder/foo.c",
            "/Sources/clib/bar.h",
            "/Sources/clib/bar.c",
            "/done"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            targets: [
                try TargetDescription(
                    name: "clib",
                    path: "Sources",
                    sources: ["clib", "clib/subfolder"]
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { result, _ in
            try result.checkModule("clib") { module in
                module.checkSources(sources: [RelativePath("clib").appending(components: "bar.c").pathString, RelativePath("clib").appending(components: "subfolder", "foo.c").pathString])
            }
        }
    }

    @Test
    func testDeclaredExecutableProducts() throws {
        // Check that declaring executable product doesn't collide with the
        // inferred products.
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/exec/main.swift",
            "/Sources/foo/foo.swift"
        )

        var manifest = Manifest.createRootManifest(
            displayName: "pkg",
            products: [
                try ProductDescription(name: "exec", type: .executable, targets: ["exec", "foo"]),
            ],
            targets: [
                try TargetDescription(name: "foo"),
                try TargetDescription(name: "exec"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { _ in }
            try package.checkModule("exec") { _ in }
            package.checkProduct("exec") { product in
                product.check(type: .executable, targets: ["exec", "foo"])
            }
        }

        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            products: [],
            targets: [
                try TargetDescription(name: "foo"),
                try TargetDescription(name: "exec"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { _ in }
            try package.checkModule("exec") { _ in }
            package.checkProduct("exec") { product in
                product.check(type: .executable, targets: ["exec"])
            }
        }

        // If we already have an explicit product, we shouldn't create an
        // implicit one.
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            products: [
                try ProductDescription(name: "exec1", type: .executable, targets: ["exec"]),
            ],
            targets: [
                try TargetDescription(name: "foo"),
                try TargetDescription(name: "exec"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { _ in }
            try package.checkModule("exec") { _ in }
            package.checkProduct("exec1") { product in
                product.check(type: .executable, targets: ["exec"])
            }
        }
    }

    @Test
    func testExecutableTargets() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/exec1/exec.swift",
            "/Sources/exec2/main.swift",
            "/Sources/lib/lib.swift"
        )

        // Check that an explicitly declared target without a main source file works.
        var manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_5,
            products: [
                try ProductDescription(name: "exec1", type: .executable, targets: ["exec1", "lib"]),
            ],
            targets: [
                try TargetDescription(name: "exec1", type: .executable),
                try TargetDescription(name: "lib"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { _ in }
            try package.checkModule("exec1") { _ in }
            package.checkProduct("exec1") { product in
                product.check(type: .executable, targets: ["exec1", "lib"])
            }
        }

        // Check that products are inferred for explicitly declared executable targets.
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_5,
            products: [],
            targets: [
                try TargetDescription(name: "exec1", type: .executable),
                try TargetDescription(name: "lib"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { _ in }
            try package.checkModule("exec1") { _ in }
            package.checkProduct("exec1") { product in
                product.check(type: .executable, targets: ["exec1"])
            }
        }

        // Check that products are not inferred if there is an explicit executable product.
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_5,
            products: [
                try ProductDescription(name: "exec1", type: .executable, targets: ["exec1"]),
            ],
            targets: [
                try TargetDescription(name: "lib"),
                try TargetDescription(name: "exec1", type: .executable),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { _ in }
            try package.checkModule("exec1") { _ in }
            package.checkProduct("exec1") { product in
                product.check(type: .executable, targets: ["exec1"])
            }
        }

        // Check that an explicitly declared target with a main source file still works.
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_5,
            products: [
                try ProductDescription(name: "exec1", type: .executable, targets: ["exec1"]),
            ],
            targets: [
                try TargetDescription(name: "lib"),
                try TargetDescription(name: "exec1", type: .executable),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { _ in }
            try package.checkModule("exec1") { _ in }
            package.checkProduct("exec1") { product in
                product.check(type: .executable, targets: ["exec1"])
            }
        }

        // Check that a inferred target with a main source file still works but yields a warning.
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_5,
            products: [
                try ProductDescription(name: "exec2", type: .executable, targets: ["exec2"]),
            ],
            targets: [
                try TargetDescription(name: "lib"),
                try TargetDescription(name: "exec2"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(
                diagnostic: "'exec2' was identified as an executable target given the presence of a 'main' file. Starting with tools version 5.4.0 executable targets should be declared as 'executableTarget()'",
                severity: .warning
            )
            try package.checkModule("lib") { _ in }
            try package.checkModule("exec2") { _ in }
            package.checkProduct("exec2") { product in
                product.check(type: .executable, targets: ["exec2"])
            }
        }
    }

    @Test
    func testTestEntryPointFound() throws {
        try SwiftModule.testEntryPointNames.forEach { name in
            let fs = InMemoryFileSystem(emptyFiles:
                "/swift/exe/foo.swift",
                "/\(name)",
                "/swift/tests/footests.swift"
            )

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "exe", path: "swift/exe"),
                    try TargetDescription(name: "tests", path: "swift/tests", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, _ in
                try package.checkModule("exe") { module in
                    module.check(c99name: "exe", type: .library)
                    module.checkSources(root: "/swift/exe", paths: "foo.swift")
                }

                try package.checkModule("tests") { module in
                    module.check(c99name: "tests", type: .test)
                    module.checkSources(root: "/swift/tests", paths: "footests.swift")
                }

                package.checkProduct("pkgPackageTests") { product in
                    product.check(type: .test, targets: ["tests"])
                    product.check(testEntryPointPath: "/\(name)")
                }
            }
        }
    }

    @Test(
        .tags(
            Tag.Feature.PackageType.Executable,
            Tag.Feature.PackageType.Library,
        ),
    )
    func testTestManifestSearch() throws {
        try withKnownIssue(isIntermittent: true) {
            let fs = InMemoryFileSystem(emptyFiles:
                "/pkg/foo.swift",
                "/pkg/footests.swift"
            )

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(
                        name: "exe",
                        path: "./",
                        sources: ["foo.swift"]
                    ),
                    try TargetDescription(
                        name: "tests",
                        path: "./",
                        sources: ["footests.swift"],
                        type: .test
                    ),
                ]
            )
            try PackageBuilderTester(manifest, path: "/pkg", in: fs) { package, _ in
                try package.checkModule("exe") { _ in }
                try package.checkModule("tests") { _ in }

                package.checkProduct("pkgPackageTests") { product in
                    product.check(type: .test, targets: ["tests"])
                    product.check(testEntryPointPath: nil)
                }
            }
        } when: {
            ProcessInfo.hostOperatingSystem == .windows
        }
    }

    @Test
    func testEmptyProductNameError() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Sources/best/best.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            products: [
                try ProductDescription(name: "", type: .library(.automatic), targets: ["best"]),
            ],
            targets: [
                try TargetDescription(name: "best"),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(diagnostic: "product names can not be empty", severity: .error)
        }
    }

    @Test
    func testMultipleTestEntryPointsError() throws {
        let name = SwiftModule.defaultTestEntryPointName
        let swift: AbsolutePath = "/swift"

        let fs = InMemoryFileSystem(emptyFiles:
            AbsolutePath.root.appending(components: name).pathString,
            swift.appending(components: name).pathString,
            swift.appending(components: "tests", "footests.swift").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "tests",
                    path: "swift/tests",
                    type: .test
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(diagnostic: "package '\(package.packageIdentity)' has multiple test entry point files: \(try! AbsolutePath(validating: "/\(name)")), \(swift.appending(components: name))", severity: .error)
        }
    }

    @Test
    func testCustomTargetPaths() throws {
        let Sources: AbsolutePath = "/Sources"
        let swift: RelativePath = "swift"
        let bar: AbsolutePath = "/bar"

        let fs = InMemoryFileSystem(emptyFiles:
            "/mah/target/exe/swift/exe/main.swift",
            "/mah/target/exe/swift/exe/foo.swift",
            "/mah/target/exe/swift/bar.swift",
            "/mah/target/exe/shouldBeIgnored.swift",
            "/mah/target/exe/foo.c",
            Sources.appending(components: "foo", "foo.swift").pathString,
            bar.appending(components: "bar", "foo.swift").pathString,
            bar.appending(components: "bar", "excluded.swift").pathString,
            bar.appending(components: "bar", "fixture", "fix1.swift").pathString,
            bar.appending(components: "bar", "fixture", "fix2.swift").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "exe",
                    path: "mah/target/exe",
                    sources: [swift.pathString]),
                try TargetDescription(
                    name: "clib",
                    path: "mah/target/exe",
                    sources: ["foo.c"]),
                try TargetDescription(
                    name: "foo"),
                try TargetDescription(
                    name: "bar",
                    path: "bar",
                    exclude: ["bar/excluded.swift", "bar/fixture"],
                    sources: ["bar"]),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            package.checkPredefinedPaths(target: Sources, testTarget: "/Tests")

            try package.checkModule("exe") { module in
                module.check(c99name: "exe", type: .executable)
                module.checkSources(root: "/mah/target/exe",
                    paths: swift.appending(components: "exe", "main.swift").pathString, swift.appending(components: "exe", "foo.swift").pathString, swift.appending(components: "bar.swift").pathString)
            }

            try package.checkModule("clib") { module in
                module.check(c99name: "clib", type: .library)
                module.checkSources(root: "/mah/target/exe", paths: "foo.c")
            }

            try package.checkModule("foo") { module in
                module.check(c99name: "foo", type: .library)
                module.checkSources(root: "/Sources/foo", paths: "foo.swift")
            }

            try package.checkModule("bar") { module in
                module.check(c99name: "bar", type: .library)
                module.checkSources(root: bar.pathString, paths: RelativePath("bar").appending(components: "foo.swift").pathString)
            }

            package.checkProduct("exe") { _ in }
        }
    }

    @Test
    func testCustomTargetPathsOverlap() throws {
        let bar: AbsolutePath = "/target/bar"

        let fs = InMemoryFileSystem(emptyFiles:
            bar.appending(components: "bar.swift").pathString,
            bar.appending(components: "Tests", "barTests.swift").pathString
        )

        var manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "bar",
                    path: "target/bar"),
                try TargetDescription(
                    name: "barTests",
                    path: "target/bar/Tests",
                    type: .test),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(diagnostic: "target 'barTests' has overlapping sources: \(bar.appending(components: "Tests", "barTests.swift"))", severity: .error)
        }

        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "bar",
                    path: "target/bar",
                    exclude: ["Tests"]),
                try TargetDescription(
                    name: "barTests",
                    path: "target/bar/Tests",
                    type: .test),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            package.checkPredefinedPaths(target: "/Sources", testTarget: "/Tests")

            try package.checkModule("bar") { module in
                module.check(c99name: "bar", type: .library)
                module.checkSources(root: "/target/bar", paths: "bar.swift")
            }

            try package.checkModule("barTests") { module in
                module.check(c99name: "barTests", type: .test)
                module.checkSources(root: bar.appending(components: "Tests").pathString, paths: "barTests.swift")
            }

            package.checkProduct("pkgPackageTests")
        }
    }

    @Test
    func testPublicHeadersPath() throws {
        let Sources: AbsolutePath = "/Sources"
        let Tests: AbsolutePath = "/Tests"

        let fs = InMemoryFileSystem(emptyFiles:
            Sources.appending(components: "Foo", "inc", "module.modulemap").pathString,
            Sources.appending(components: "Foo", "inc", "Foo.h").pathString,
            Sources.appending(components: "Foo", "Foo_private.h").pathString,
            Sources.appending(components: "Foo", "Foo.c").pathString,
            Sources.appending(components: "Bar", "include", "module.modulemap").pathString,
            Sources.appending(components: "Bar", "include", "Bar.h").pathString,
            Sources.appending(components: "Bar", "Bar.c").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            targets: [
                try TargetDescription(
                    name: "Foo",
                    publicHeadersPath: "inc"),
                try TargetDescription(
                    name: "Bar"),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            package.checkPredefinedPaths(target: Sources, testTarget: Tests)

            try package.checkModule("Foo") { module in
                let clangTarget = try #require(module.target as? ClangModule)
                #expect(clangTarget.headers.map{ $0.pathString } == [Sources.appending(components: "Foo", "Foo_private.h").pathString, Sources.appending(components: "Foo", "inc", "Foo.h").pathString])
                module.check(c99name: "Foo", type: .library)
                module.checkSources(root: Sources.appending(components: "Foo").pathString, paths: "Foo.c")
                module.check(includeDir: Sources.appending(components: "Foo", "inc").pathString)
                module.check(moduleMapType: .custom(Sources.appending(components: "Foo", "inc", "module.modulemap")))
            }

            try package.checkModule("Bar") { module in
                module.check(c99name: "Bar", type: .library)
                module.checkSources(root: Sources.appending(components: "Bar").pathString, paths: "Bar.c")
                module.check(includeDir: Sources.appending(components: "Bar", "include").pathString)
                module.check(moduleMapType: .custom(Sources.appending(components: "Bar", "include", "module.modulemap")))
            }
        }
    }

    @Test
    func testInvalidPublicHeadersPath() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/inc/module.modulemap",
            "/Sources/Foo/inc/Foo.h",
            "/Sources/Foo/Foo.c",
            "/Sources/Bar/include/module.modulemap",
            "/Sources/Bar/include/Bar.h",
            "/Sources/Bar/Bar.c"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            targets: [
                try TargetDescription(
                    name: "Foo",
                    publicHeadersPath: "/inc"),
                try TargetDescription(
                    name: "Bar"),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(diagnostic: "invalid relative path \'/inc\'; relative path should not begin with \'\(AbsolutePath.root)\'", severity: .error)
        }
    }

    @Test
    func testTestsLayoutsv4() throws {
        let Sources: AbsolutePath = "/Sources"

        let fs = InMemoryFileSystem(emptyFiles:
            Sources.appending(components: "A", "main.swift").pathString,
            "/Tests/B/Foo.swift",
            "/Tests/ATests/Foo.swift",
            "/Tests/TheTestOfA/Foo.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            targets: [
                try TargetDescription(name: "A"),
                try TargetDescription(name: "TheTestOfA", dependencies: ["A"], type: .test),
                try TargetDescription(name: "ATests", type: .test),
                try TargetDescription(name: "B", type: .test),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            package.checkPredefinedPaths(target: Sources, testTarget: "/Tests")

            try package.checkModule("A") { module in
                module.check(c99name: "A", type: .executable)
                module.checkSources(root: "/Sources/A", paths: "main.swift")
            }

            try package.checkModule("TheTestOfA") { module in
                module.check(c99name: "TheTestOfA", type: .test)
                module.checkSources(root: "/Tests/TheTestOfA", paths: "Foo.swift")
                module.check(targetDependencies: ["A"])
            }

            try package.checkModule("B") { module in
                module.check(c99name: "B", type: .test)
                module.checkSources(root: "/Tests/B", paths: "Foo.swift")
                module.check(targetDependencies: [])
            }

            try package.checkModule("ATests") { module in
                module.check(c99name: "ATests", type: .test)
                module.checkSources(root: "/Tests/ATests", paths: "Foo.swift")
                module.check(targetDependencies: [])
            }

            package.checkProduct("FooPackageTests") { _ in }
            package.checkProduct("A") { _ in }
        }
    }

    @Test
    func testMultipleTestProducts() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/foo.swift",
            "/Tests/fooTests/foo.swift",
            "/Tests/barTests/bar.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(name: "foo"),
                try TargetDescription(name: "fooTests", type: .test),
                try TargetDescription(name: "barTests", type: .test),
            ]
        )

        try PackageBuilderTester(manifest, shouldCreateMultipleTestProducts: true, in: fs) { package, _ in
            try package.checkModule("foo") { _ in }
            try package.checkModule("fooTests") { _ in }
            try package.checkModule("barTests") { _ in }
            package.checkProduct("fooTests") { product in
                product.check(type: .test, targets: ["fooTests"])
            }
            package.checkProduct("barTests") { product in
                product.check(type: .test, targets: ["barTests"])
            }
        }

        try PackageBuilderTester(manifest, shouldCreateMultipleTestProducts: false, in: fs) { package, _ in
            try package.checkModule("foo") { _ in }
            try package.checkModule("fooTests") { _ in }
            try package.checkModule("barTests") { _ in }
            package.checkProduct("pkgPackageTests") { product in
                product.check(type: .test, targets: ["barTests", "fooTests"])
            }
        }
    }

    @Test
    func testCustomTargetDependencies() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/Foo.swift",
            "/Sources/Bar/Bar.swift",
            "/Sources/Baz/Baz.swift")

        // Direct.
        var manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(name: "Foo", dependencies: ["Bar"]),
                try TargetDescription(name: "Bar"),
                try TargetDescription(name: "Baz"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(c99name: "Foo", type: .library)
                module.checkSources(root: "/Sources/Foo", paths: "Foo.swift")
                module.check(targetDependencies: ["Bar"])
            }

            for target in ["Bar", "Baz"] {
                try package.checkModule(target) { module in
                    module.check(c99name: target, type: .library)
                    module.checkSources(root: "/Sources/\(target)", paths: "\(target).swift")
                }
            }
        }

        // Transitive.
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(name: "Foo", dependencies: ["Bar"]),
                try TargetDescription(name: "Bar", dependencies: ["Baz"]),
                try TargetDescription(name: "Baz"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(c99name: "Foo", type: .library)
                module.checkSources(root: "/Sources/Foo", paths: "Foo.swift")
                module.check(targetDependencies: ["Bar"])
            }

            try package.checkModule("Bar") { module in
                module.check(c99name: "Bar", type: .library)
                module.checkSources(root: "/Sources/Bar", paths: "Bar.swift")
                module.check(targetDependencies: ["Baz"])
            }

            try package.checkModule("Baz") { module in
                module.check(c99name: "Baz", type: .library)
                module.checkSources(root: "/Sources/Baz", paths: "Baz.swift")
            }
        }
    }

    @Test
    func testTargetDependencies() throws {
        let Sources: AbsolutePath = "/Sources"

        let fs = InMemoryFileSystem(emptyFiles:
            Sources.appending(components: "Foo", "Foo.swift").pathString,
            Sources.appending(components: "Bar", "Bar.swift").pathString,
            Sources.appending(components: "Baz", "Baz.swift").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(name: "Bar"),
                try TargetDescription(name: "Baz"),
                try TargetDescription(
                    name: "Foo",
                    dependencies: ["Bar", "Baz", "Bam"]),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in

            package.checkPredefinedPaths(target: Sources, testTarget: "/Tests")

            try package.checkModule("Foo") { module in
                module.check(c99name: "Foo", type: .library)
                module.checkSources(root: Sources.appending(components: "Foo").pathString, paths: "Foo.swift")
                module.check(targetDependencies: ["Bar", "Baz"])
                module.check(productDependencies: [.init(name: "Bam", package: nil)])
            }

            for target in ["Bar", "Baz"] {
                try package.checkModule(target) { module in
                    module.check(c99name: target, type: .library)
                    module.checkSources(root: "/Sources/\(target)", paths: "\(target).swift")
                }
            }
        }
    }

    /// Starting with tools version 5.9, packages are permitted to place
    /// sources anywhere in ./Sources when a package has a single target.
    @Test
    func testRelaxedSourceLocationSingleTargetRegular() throws {
        let predefinedSourceDir = PackageBuilder.suggestedPredefinedSourceDirectory(type: .regular)
        do {
            // Single target: Sources are expected in ./Sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random"),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    #expect("/\(predefinedSourceDir)" == result.target.path)
                }
            }
        }
        do {
            // Single target: Sources are expected in ./Sources.
            // In this case, there is a stray source file at the top-level, and no sources
            // under ./Sources, so the target Random has no sources.
            // This results in a *warning* that there are no sources for the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random"),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target Random should be located under '\(predefinedSourceDir)/Random', '\(predefinedSourceDir)', or a custom sources path can be set with the 'path' property in Package.swift", severity: .warning)
            }
        }
        do {
            // Single target: Sources are expected in ./Sources. In this case,
            // there is a stray source file at the top-level which is ignored.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift",
                "/\(predefinedSourceDir)/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random"),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random")
            }
        }
        do {
            // Single target: Sources can be expected in ./Sources/<target>.
            // If that directory exists, stray sources inside ./Sources will
            // not be included in the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Stray.swift",
                "/\(predefinedSourceDir)/Random/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random"),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    result.checkSources(paths: "Random.swift")
                }
            }
        }
        do {
            // Multiple targets: Sources are expected in their respective subdirectories
            // under Sources
            let fs = InMemoryFileSystem(emptyFiles:
                "/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "TargetA"),
                    try TargetDescription(name: "TargetB"),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target TargetA should be located under '\(predefinedSourceDir)/TargetA', or a custom sources path can be set with the 'path' property in Package.swift", severity: .error)
            }
        }
    }

    @Test
    func testRelaxedSourceLocationSingleTargetTest() throws {
        let predefinedSourceDir = PackageBuilder.suggestedPredefinedSourceDirectory(type: .test)
        do {
            // Single target: Sources are expected in ./Sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "MyTests", type: .test),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("MyTests") { result in
                    #expect("/\(predefinedSourceDir)" == result.target.path)
                }
                package.checkProduct("pkgPackageTests")
            }
        }
        do {
            // Single target: Sources are expected in ./Tests.
            // In this case, there is a stray source file at the top-level, and no sources
            // under ./Tests, so the target RandomTests has no sources.
            // This results in a *warning* that there are no sources for the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "RandomTests", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target RandomTests should be located under '\(predefinedSourceDir)/RandomTests', '\(predefinedSourceDir)', or a custom sources path can be set with the 'path' property in Package.swift", severity: .warning)
            }
        }
        do {
            // Single target: Sources are expected in ./Tests. In this case,
            // there is a stray source file at the top-level which is ignored.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift",
                "/\(predefinedSourceDir)/RandomTests.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "RandomTests", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("RandomTests")
                package.checkProduct("pkgPackageTests")
            }
        }
        do {
            // Single target: Sources can be expected in ./Tests/<target>.
            // If that directory exists, stray sources inside ./Tests will
            // not be included in the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Stray.swift",
                "/\(predefinedSourceDir)/RandomTests/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "RandomTests", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("RandomTests") { result in
                    result.checkSources(paths: "Random.swift")
                }
                package.checkProduct("pkgPackageTests")
            }
        }
        do {
            // Multiple targets: Sources are expected in their respective subdirectories
            // under Sources
            let fs = InMemoryFileSystem(emptyFiles:
                "/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "TargetA", type: .test),
                    try TargetDescription(name: "TargetB", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target TargetA should be located under '\(predefinedSourceDir)/TargetA', or a custom sources path can be set with the 'path' property in Package.swift", severity: .error)
            }
        }
    }

    @Test
    func testRelaxedSourceLocationSingleTargetPlugin() throws {
        let predefinedSourceDir = PackageBuilder.suggestedPredefinedSourceDirectory(type: .plugin)
        do {
            // Single target: Sources are expected in ./Sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "MyPlugin", type: .plugin, pluginCapability: .buildTool),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("MyPlugin") { result in
                    result.checkSources(root: result.target.path.appending(component: predefinedSourceDir).pathString, paths: "Foo.swift")
                }
            }
        }
        do {
            // Single target: Sources are expected in ./Plugins.
            // In this case, there is a stray source file at the top-level, and no sources
            // under ./Plugins, so the target Random has no sources.
            // This results in a *warning* that there are no sources for the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .plugin, pluginCapability: .buildTool),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target Random should be located under '\(predefinedSourceDir)/Random', '\(predefinedSourceDir)', or a custom sources path can be set with the 'path' property in Package.swift", severity: .warning)
            }
        }

        do {
            // Single target: Sources are expected in ./Plugins. In this case,
            // there is a stray source file at the top-level which is ignored.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift",
                "/\(predefinedSourceDir)/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .plugin, pluginCapability: .buildTool),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random")
            }
        }
        do {
            // Single target: Sources can be expected in ./Plugins/<target>.
            // If that directory exists, stray sources inside ./Plugins will
            // not be included in the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Stray.swift",
                "/\(predefinedSourceDir)/Random/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .plugin, pluginCapability: .buildTool),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    result.checkSources(paths: "Random.swift")
                }
            }
        }
        do {
            // Multiple targets: Sources are expected in their respective subdirectories
            // under Sources
            let fs = InMemoryFileSystem(emptyFiles:
                "/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "TargetA", type: .plugin, pluginCapability: .buildTool),
                    try TargetDescription(name: "TargetB", type: .plugin, pluginCapability: .buildTool),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target TargetA should be located under '\(predefinedSourceDir)/TargetA', or a custom sources path can be set with the 'path' property in Package.swift", severity: .error)
            }
        }
    }

    @Test
    func testRelaxedSourceLocationSingleTargetExecutable() throws {
        let predefinedSourceDir = PackageBuilder.suggestedPredefinedSourceDirectory(type: .executable)
        do {
            // Single target: Sources are expected in ./Sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "MyExe", type: .executable),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("MyExe") { result in
                    #expect("/\(predefinedSourceDir)" == result.target.path)
                }
                package.checkProduct("MyExe")
            }
        }
        do {
            // Single target: Sources are expected in ./Sources.
            // In this case, there is a stray source file at the top-level, and no sources
            // under ./Sources, so the target Random has no sources.
            // This results in a *warning* that there are no sources for the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .executable),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target Random should be located under '\(predefinedSourceDir)/Random', '\(predefinedSourceDir)', or a custom sources path can be set with the 'path' property in Package.swift", severity: .warning)
            }
        }
        do {
            // Single target: Sources are expected in ./Sources. In this case,
            // there is a stray source file at the top-level which is ignored.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift",
                "/\(predefinedSourceDir)/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .executable)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random")
                package.checkProduct("Random")
            }
        }
        do {
            // Single target: Sources can be expected in ./Sources/<target>.
            // If that directory exists, stray sources inside ./Sources will
            // not be included in the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Stray.swift",
                "/\(predefinedSourceDir)/Random/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .executable)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    result.checkSources(paths: "Random.swift")
                }
                package.checkProduct("Random")
            }
        }
        do {
            // Multiple targets: Sources are expected in their respective subdirectories
            // under Sources
            let fs = InMemoryFileSystem(emptyFiles:
                "/Foo.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "TargetA", type: .executable),
                    try TargetDescription(name: "TargetB", type: .executable)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target TargetA should be located under '\(predefinedSourceDir)/TargetA', or a custom sources path can be set with the 'path' property in Package.swift", severity: .error)
            }
        }
    }

    @Test
    func testRelaxedSourceLocationSingleTargetSystem() throws {
        let predefinedSourceDir = PackageBuilder.suggestedPredefinedSourceDirectory(type: .system)
        do {
            // Single target: Sources are expected in ./Sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/module.modulemap"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Foo", type: .system),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Foo") { result in
                    #expect("/\(predefinedSourceDir)" == result.target.path)
                }
            }
        }
        do {
            // Single target: Sources are expected in ./Sources.
            // In this case, there is a stray source file at the top-level, and no sources
            // under ./Sources, so the target Random has no sources.
            // This results in a *warning* that there are no sources for the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .system),
                ]
            )
            let map = "/\(predefinedSourceDir)/module.modulemap"
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
#if _runtime(_ObjC)
                diagnostics.check(diagnostic: "package has unsupported layout; missing system target module map at '\(map)'", severity: .error)
#else
                // FIXME: there is a memory leak here
                diagnostics.check(diagnostic: "package has unsupported layout; missing system target module map at '\(String(cString: map.fileSystemRepresentation))'", severity: .error)
#endif
            }
        }
        do {
            // Single target: Sources are expected in ./Sources. In this case,
            // there is a stray source file at the top-level which is ignored.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift",
                "/\(predefinedSourceDir)/module.modulemap"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .system)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random")
            }
        }
        do {
            // Single target: Sources can be expected in ./Sources/<target>.
            // If that directory exists, stray sources inside ./Sources will
            // not be included in the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Stray.swift",
                "/\(predefinedSourceDir)/module.modulemap"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .system)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    result.checkSources()
                }
            }
        }
        do {
            // Multiple targets: Sources are expected in their respective subdirectories
            // under Sources
            let fs = InMemoryFileSystem(emptyFiles:
                "/Foo.swift")

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "TargetA", type: .system),
                    try TargetDescription(name: "TargetB", type: .system)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target TargetA should be located under '\(predefinedSourceDir)/TargetA', or a custom sources path can be set with the 'path' property in Package.swift", severity: .error)
            }
        }
    }

    @Test
    func testRelaxedSourceLocationSingleTargetMacro() throws {
        let predefinedSourceDir = PackageBuilder.suggestedPredefinedSourceDirectory(type: .macro)
        do {
            // Single target: Sources are expected in ./Sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Foo.swift"
            )

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Foo", type: .macro),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Foo") { result in
                    #expect("/\(predefinedSourceDir)" == result.target.path)
                }
                package.checkProduct("Foo")
            }
        }
        do {
            // Single target: Sources are expected in ./Sources.
            // In this case, there is a stray source file at the top-level, and no sources
            // under ./Sources, so the target Random has no sources.
            // This results in a *warning* that there are no sources for the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift")

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .macro),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target Random should be located under '\(predefinedSourceDir)/Random', '\(predefinedSourceDir)', or a custom sources path can be set with the 'path' property in Package.swift", severity: .warning)
            }
        }
        do {
            // Single target: Sources are expected in ./Sources. In this case,
            // there is a stray source file at the top-level which is ignored.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Stray.swift",
                "/\(predefinedSourceDir)/Random.swift")

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .macro)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    result.checkSources(root: "/\(predefinedSourceDir)", paths: "Random.swift")
                }
                package.checkProduct("Random")
            }
        }
        do {
            // Single target: Sources can be expected in ./Sources/<target>.
            // If that directory exists, stray sources inside ./Sources will
            // not be included in the target.
            let fs = InMemoryFileSystem(emptyFiles:
                "/\(predefinedSourceDir)/Stray.swift",
                "/\(predefinedSourceDir)/Random/Random.swift"
            )
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "Random", type: .macro)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                try package.checkModule("Random") { result in
                    result.checkSources(root: "/\(predefinedSourceDir)/Random", paths: "Random.swift")
                }
                package.checkProduct("Random")
            }
        }
        do {
            // Multiple targets: Sources are expected in their respective subdirectories
            // under Sources
            let fs = InMemoryFileSystem(emptyFiles:
                "/Foo.swift")

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                toolsVersion: .v5_9,
                targets: [
                    try TargetDescription(name: "TargetA", type: .macro),
                    try TargetDescription(name: "TargetB", type: .macro)
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "Source files for target TargetA should be located under '\(predefinedSourceDir)/TargetA', or a custom sources path can be set with the 'path' property in Package.swift", severity: .error)
            }
        }
    }

    @Test
    func testStrictSourceLocationPre5_9() throws {
        do {
            for fs in [
                InMemoryFileSystem(emptyFiles:
                                    "/Sources/Foo.swift"),
                InMemoryFileSystem(emptyFiles:
                                    "/Stray.swift"),
                InMemoryFileSystem(emptyFiles:
                                    "/Stray.swift",
                                   "/Sources/Random.swift"),
            ] {
                let manifest = Manifest.createRootManifest(
                    displayName: "pkg",
                    targets: [
                        try TargetDescription(name: "Random"),
                    ]
                )
                try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                    diagnostics.check(diagnostic: .contains("Source files for target Random should be located under 'Sources/Random'"), severity: .error)
                }
            }
        }
    }

    @Test
    func testManifestTargetDeclErrors() throws {
        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/src/pkg/Foo.swift")
            // Reference an invalid dependency.
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "pkg", dependencies: [.target(name: "Foo")]),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: .contains("Source files for target Foo should be located under 'Sources/Foo'"), severity: .error)
            }
        }

        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/Sources/pkg/Foo.swift")
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "pkg", dependencies: []),
                    try TargetDescription(name: "pkgTests", dependencies: [], type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: .contains("Source files for target pkgTests should be located under 'Tests/pkgTests'"), severity: .error)
            }
        }

        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/Source/pkg/Foo.swift")
            // Reference self in dependencies.
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "pkg", dependencies: [.target(name: "pkg")]),
                ],
                traits: []
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "cyclic dependency declaration found: pkg -> pkg", severity: .error)
            }
        }

        do {
            let fs = InMemoryFileSystem()
            // Binary target.
            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "foo", url: "https://foo.com/foo.zip", type: .binary, checksum: "checksum"),
                    try TargetDescription(name: "foo2", path: "./foo2.zip", type: .binary)
                ]
            )

            try fs.writeFileContents("/foo2.zip", bytes: "")

            let binaryArtifacts = [
                "foo": BinaryArtifact(kind: .xcframework, originURL: "https://foo.com/foo.zip", path: "/foo.xcframework"),
                "foo2": BinaryArtifact(kind: .xcframework, originURL: nil, path: "/foo2.xcframework")
            ]
            try PackageBuilderTester(manifest, binaryArtifacts: binaryArtifacts, in: fs) { package, _ in
                try package.checkModule("foo")
                try package.checkModule("foo2")
            }
        }

        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/Sources/pkg1/Foo.swift",
                "/Sources/pkg2/Foo.swift",
                "/Sources/pkg3/Foo.swift"
            )
            // Cyclic dependency.
            var manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "pkg1", dependencies: ["pkg2"]),
                    try TargetDescription(name: "pkg2", dependencies: ["pkg3"]),
                    try TargetDescription(name: "pkg3", dependencies: ["pkg1"]),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "cyclic dependency declaration found: pkg1 -> pkg2 -> pkg3 -> pkg1", severity: .error)
            }

            manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "pkg1", dependencies: ["pkg2"]),
                    try TargetDescription(name: "pkg2", dependencies: ["pkg3"]),
                    try TargetDescription(name: "pkg3", dependencies: ["pkg2"]),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "cyclic dependency declaration found: pkg1 -> pkg2 -> pkg3 -> pkg2", severity: .error)
            }
        }

        do {
            let pkg2: AbsolutePath = "/Sources/pkg2"

            // Reference a target which doesn't have sources.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Sources/pkg1/Foo.swift",
                pkg2.appending(components: "readme.txt").pathString
            )

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "pkg1", dependencies: ["pkg2"]),
                    try TargetDescription(name: "pkg2"),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
                diagnostics.check(
                    diagnostic: .contains("Source files for target pkg2 should be located under 'Sources/pkg2'"),
                    severity: .warning
                )
                try package.checkModule("pkg1") { module in
                    module.check(c99name: "pkg1", type: .library)
                    module.checkSources(root: "/Sources/pkg1", paths: "Foo.swift")
                }
            }
        }

        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/Sources/Foo/Foo.c",
                "/Sources/Bar/Bar.c")

            var manifest = Manifest.createRootManifest(
                displayName: "Foo",
                targets: [
                    try TargetDescription(name: "Foo", publicHeadersPath: "../inc"),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "public headers (\"include\") directory path for 'Foo' is invalid or not contained in the target", severity: .error)
            }

            manifest = Manifest.createRootManifest(
                displayName: "Foo",
                targets: [
                    try TargetDescription(name: "Bar", publicHeadersPath: "inc/../../../foo"),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "public headers (\"include\") directory path for 'Bar' is invalid or not contained in the target", severity: .error)
            }
        }

        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/pkg/Sources/Foo/Foo.c",
                "/foo/Bar.c")

            let manifest = Manifest.createRootManifest(
                displayName: "Foo",
                targets: [
                    try TargetDescription(name: "Foo", path: "../foo"),
                ]
            )
            try PackageBuilderTester(manifest, path: "/pkg", in: fs) { package, diagnostics in
                diagnostics.check(diagnostic: "target 'Foo' in package '\(package.packageIdentity)' is outside the package root", severity: .error)
            }
        }
        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/pkg/Sources/Foo/Foo.c",
                "/foo/Bar.c")

            let manifest = Manifest.createRootManifest(
                displayName: "Foo",
                targets: [
                    try TargetDescription(name: "Foo", path: "/foo"),
                ]
            )
            try PackageBuilderTester(manifest, path: "/pkg", in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "target path \'/foo\' is not supported; it should be relative to package root", severity: .error)
            }
        }

        /*
        do {
            let fs = InMemoryFileSystem(emptyFiles:
                "/pkg/Sources/Foo/Foo.c",
                "/foo/Bar.c")

            let manifest = Manifest.createRootManifest(
                displayName: "Foo",
                targets: [
                    try TargetDescription(name: "Foo", path: "~/foo"),
                ]
            )
            try PackageBuilderTester(manifest, path: "/pkg", in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: "target path \'~/foo\' is not supported; it should be relative to package root", severity: .error)
            }
        }*/
    }

    @Test
    func testExecutableAsADep() throws {
        // Executable as dependency.
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/exec/main.swift",
            "/Sources/lib/lib.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(name: "lib", dependencies: ["exec"]),
                try TargetDescription(name: "exec"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("exec") { module in
                module.check(c99name: "exec", type: .executable)
                module.checkSources(root: "/Sources/exec", paths: "main.swift")
            }

            try package.checkModule("lib") { module in
                module.check(c99name: "lib", type: .library)
                module.checkSources(root: "/Sources/lib", paths: "lib.swift")
            }

            package.checkProduct("exec")
        }
    }

    @Test
    func testInvalidManifestConfigForNonSystemModules() throws {
        var fs = InMemoryFileSystem(emptyFiles:
            "/Sources/main.swift"
        )

        var manifest = Manifest.createRootManifest(
            displayName: "pkg",
            pkgConfig: "foo"
        )

        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(
                diagnostic: "configuration of package '\(package.packageIdentity)' is invalid; the 'pkgConfig' property can only be used with a System Module Package",
                severity: .error)
        }

        fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/main.c"
        )
        manifest = Manifest.createRootManifest(
            displayName: "pkg",
            providers: [.brew(["foo"])]
        )

        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(
                diagnostic: "configuration of package '\(package.packageIdentity)' is invalid; the 'providers' property can only be used with a System Module Package",
                severity: .error)
        }
    }

    @Test
    func testResolvesSystemModulePackage() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/module.modulemap")

        let manifest = Manifest.createRootManifest(displayName: "SystemModulePackage")
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("SystemModulePackage") { module in
                module.check(c99name: "SystemModulePackage", type: .systemModule)
                module.checkSources(root: "/")
            }
        }
    }

    @Test
    func testCompatibleSwiftVersions() throws {
        // Single swift executable target.
        let fs = InMemoryFileSystem(emptyFiles:
            "/foo/main.swift"
        )

        func createManifest(swiftVersions: [SwiftLanguageVersion]?) throws -> Manifest {
            return Manifest.createRootManifest(
                displayName: "pkg",
                swiftLanguageVersions: swiftVersions,
                targets: [
                    try TargetDescription(name: "foo", path: "foo"),
                ]
            )
        }

        var manifest = try createManifest(swiftVersions: [.v3, .v4])

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(swiftVersion: "4")
            }
            package.checkProduct("foo") { _ in }
        }

        manifest = try createManifest(swiftVersions: [.v3])
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(swiftVersion: "3")
            }
            package.checkProduct("foo") { _ in }
        }

        manifest = try createManifest(swiftVersions: [.v4])
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(swiftVersion: "4")
            }
            package.checkProduct("foo") { _ in }
        }

        manifest = try createManifest(swiftVersions: nil)
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(swiftVersion: "4")
            }
            package.checkProduct("foo") { _ in }
        }

        manifest = try createManifest(swiftVersions: [SwiftLanguageVersion(string: "5")!])
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("foo") { module in
                module.check(swiftVersion: "5")
            }
            package.checkProduct("foo") { _ in }
        }

        manifest = try createManifest(swiftVersions: [SwiftLanguageVersion(string: "6")!])
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("foo") { module in
                module.check(swiftVersion: "6")
            }
            package.checkProduct("foo") { _ in }
        }

        manifest = try createManifest(swiftVersions: [])
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(
                diagnostic: "package '\(package.packageIdentity)' supported Swift language versions is empty",
                severity: .error
            )
        }

        manifest = try createManifest(swiftVersions: [SwiftLanguageVersion(string: "7")!])
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            diagnostics.check(
                diagnostic: "package '\(package.packageIdentity)' requires minimum Swift language version 7 which is not supported by the current tools version (\(ToolsVersion.current))",
                severity: .error
            )
        }
    }

    @Test
    func testPredefinedTargetSearchError() throws {

        do {
            // We should look only in one of the predefined search paths.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Source/Foo/Foo.swift",
                "/src/Bar/Bar.swift")

            let manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "Foo", dependencies: ["Bar"]),
                    try TargetDescription(name: "Bar"),
                ]
            )

            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: .contains("Source files for target Bar should be located under 'Sources/Bar'"), severity: .error)
            }
        }

        do {
            // We should look only in one of the predefined search paths.
            let fs = InMemoryFileSystem(emptyFiles:
                "/Source/Foo/Foo.swift",
                "/Tests/FooTests/Foo.swift",
                "/Source/BarTests/Foo.swift")

            var manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "BarTests", type: .test),
                    try TargetDescription(name: "FooTests", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
                diagnostics.check(diagnostic: .contains("Source files for target BarTests should be located under 'Tests/BarTests'"), severity: .error)
            }

            // We should be able to fix this by using custom paths.
            manifest = Manifest.createRootManifest(
                displayName: "pkg",
                targets: [
                    try TargetDescription(name: "BarTests", path: "Source/BarTests", type: .test),
                    try TargetDescription(name: "FooTests", type: .test),
                ]
            )
            try PackageBuilderTester(manifest, in: fs) { package, _ in
                try package.checkModule("BarTests") { module in
                    module.check(c99name: "BarTests", type: .test)
                }
                try package.checkModule("FooTests") { module in
                    module.check(c99name: "FooTests", type: .test)
                }
                package.checkProduct("pkgPackageTests") { _ in }
            }
        }
    }

    @Test
    func testSpecifiedCustomPathDoesNotExist() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Foo.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            targets: [
                try TargetDescription(name: "Foo", path: "./NotExist")
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(diagnostic: "invalid custom path './NotExist' for target 'Foo'", severity: .error)
        }
    }

    @Test
    func testSpecialTargetDir() throws {
        let src: AbsolutePath = "/src"
        // Special directory should be src because both target and test target are under it.
        let fs = InMemoryFileSystem(emptyFiles:
            src.appending(components: "A", "Foo.swift").pathString,
            src.appending(components: "ATests", "Foo.swift").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            targets: [
                try TargetDescription(name: "A"),
                try TargetDescription(name: "ATests", type: .test),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            package.checkPredefinedPaths(target: src, testTarget: src)

            try package.checkModule("A") { module in
                module.check(c99name: "A", type: .library)
            }
            try package.checkModule("ATests") { module in
                module.check(c99name: "ATests", type: .test)
            }

            package.checkProduct("FooPackageTests") { _ in }
        }
    }

    @Test
    func testExcludes() throws {
        // The exclude should win if a file is in exclude as well as sources.
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/bar/barExcluded.swift",
            "/Sources/bar/bar.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "bar",
                    exclude: ["barExcluded.swift",],
                    sources: ["bar.swift", "barExcluded.swift"]
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("bar") { module in
                module.check(c99name: "bar", type: .library)
                module.checkSources(root: "/Sources/bar", paths: "bar.swift")
            }
        }
    }

    @Test
    func testDuplicateProducts() throws {
        // Check that declaring executable product doesn't collide with the
        // inferred products.
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/foo.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            products: [
                try ProductDescription(name: "foo", type: .library(.automatic), targets: ["foo"]),
                try ProductDescription(name: "foo", type: .library(.static), targets: ["foo"]),
                try ProductDescription(name: "foo", type: .library(.dynamic), targets: ["foo"]),
                try ProductDescription(name: "foo-dy", type: .library(.dynamic), targets: ["foo"]),
            ],
            targets: [
                try TargetDescription(name: "foo"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("foo") { _ in }
            package.checkProduct("foo") { product in
                product.check(type: .library(.automatic), targets: ["foo"])
            }
            package.checkProduct("foo-dy") { product in
                product.check(type: .library(.dynamic), targets: ["foo"])
            }
            diagnostics.check(
                diagnostic: "ignoring duplicate product 'foo' (static library)",
                severity: .warning
            )
            diagnostics.check(
                diagnostic: "ignoring duplicate product 'foo' (dynamic library)",
                severity: .warning
            )
        }
    }

    @Test
    func testSystemPackageDeclaresTargetsDiagnostic() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/module.modulemap",
            "/Sources/foo/main.swift",
            "/Sources/bar/main.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "SystemModulePackage",
            targets: [
                try TargetDescription(name: "foo"),
                try TargetDescription(name: "bar"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("SystemModulePackage") { module in
                module.check(c99name: "SystemModulePackage", type: .systemModule)
                module.checkSources(root: "/")
            }
            diagnostics.check(
                diagnostic: "ignoring declared target(s) 'foo, bar' in the system package",
                severity: .warning
            )
        }
    }

    @Test
    func testSystemLibraryTarget() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/module.modulemap",
            "/Sources/bar/bar.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            products: [
                try ProductDescription(name: "foo", type: .library(.automatic), targets: ["foo"]),
            ],
            targets: [
                try TargetDescription(name: "foo", type: .system),
                try TargetDescription(name: "bar", dependencies: ["foo"]),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { module in
                module.check(c99name: "foo", type: .systemModule)
                module.checkSources(root: "/Sources/foo")
            }
            try package.checkModule("bar") { module in
                module.check(c99name: "bar", type: .library)
                module.checkSources(root: "/Sources/bar", paths: "bar.swift")
                module.check(targetDependencies: ["foo"])
            }
            package.checkProduct("foo") { product in
                product.check(type: .library(.automatic), targets: ["foo"])
            }
        }
    }

    @Test
    func testSystemLibraryTargetDiagnostics() throws {
        let Sources: AbsolutePath = "/Sources"

        let fs = InMemoryFileSystem(emptyFiles:
            Sources.appending(components: "foo", "module.modulemap").pathString,
            Sources.appending(components: "bar", "bar.swift").pathString
        )

        var manifest = Manifest.createRootManifest(
            displayName: "SystemModulePackage",
            products: [
                try ProductDescription(name: "foo", type: .library(.automatic), targets: ["foo", "bar"]),
            ],
            targets: [
                try TargetDescription(name: "foo", type: .system),
                try TargetDescription(name: "bar", dependencies: ["foo"]),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("foo") { _ in }
            try package.checkModule("bar") { _ in }
            diagnostics.check(
                diagnostic: "system library product foo shouldn't have a type and contain only one target",
                severity: .error
            )
        }

        manifest = Manifest.createRootManifest(
            displayName: "SystemModulePackage",
            products: [
                try ProductDescription(name: "foo", type: .library(.static), targets: ["foo"]),
            ],
            targets: [
                try TargetDescription(name: "foo", type: .system),
                try TargetDescription(name: "bar", dependencies: ["foo"]),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("foo") { _ in }
            try package.checkModule("bar") { _ in }
            diagnostics.check(
                diagnostic: "system library product foo shouldn't have a type and contain only one target",
                severity: .error
            )
        }

        manifest = Manifest.createRootManifest(
            displayName: "bar",
            products: [
                try ProductDescription(name: "bar", type: .library(.automatic), targets: ["bar"])
            ],
            targets: [
                try TargetDescription(name: "bar", type: .system)
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(
                diagnostic: "package has unsupported layout; missing system target module map at '\(Sources.appending(components: "bar", "module.modulemap"))'",
                severity: .error
            )
        }
    }

    @Test
    func testBadExecutableProductDecl() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo1/main.swift",
            "/Sources/foo2/main.swift",
            "/Sources/FooLib1/lib.swift",
            "/Sources/FooLib2/lib.swift",
            "/Plugins/Plugin1/plugin.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            products: [
                try ProductDescription(name: "foo1", type: .executable, targets: ["FooLib1"]),
                try ProductDescription(name: "foo2", type: .executable, targets: ["FooLib1", "FooLib2"]),
                try ProductDescription(name: "foo3", type: .executable, targets: ["foo1", "foo2"]),
                try ProductDescription(name: "foo3", type: .executable, targets: ["foo1", "Plugin1"])
            ],
            targets: [
                try TargetDescription(name: "foo1"),
                try TargetDescription(name: "foo2"),
                try TargetDescription(name: "FooLib1"),
                try TargetDescription(name: "FooLib2"),
                try TargetDescription(name: "Plugin1", type: .plugin, pluginCapability: .buildTool),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("foo1") { _ in }
            try package.checkModule("foo2") { _ in }
            try package.checkModule("FooLib1") { _ in }
            try package.checkModule("FooLib2") { _ in }
            try package.checkModule("Plugin1") { _ in }
            diagnostics.check(
                diagnostic: """
                    executable product 'foo1' expects target 'FooLib1' to be executable; an executable target requires \
                    a 'main.swift' file
                    """,
                severity: .error
            )
            diagnostics.check(
                diagnostic: """
                    executable product 'foo2' should have one executable target; an executable target requires a \
                    'main.swift' file
                    """,
                severity: .error
            )
            diagnostics.check(
                diagnostic: "executable product 'foo3' should not have more than one executable target",
                severity: .error
            )
            diagnostics.check(
                diagnostic: "executable product 'foo3' should not contain plugin targets (it has 'Plugin1')",
                severity: .error
            )
        }
    }

    @Test
    func testBadExecutableProductDeclWithExecutableTargetSupport() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Application/application.swift",
            "/Sources/Support/support.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            toolsVersion: .v5_4,
            products: [
                try ProductDescription(name: "single", type: .executable, targets: ["Application"]),
                try ProductDescription(name: "multiple", type: .executable, targets: ["Application", "Support"]),
            ],
            targets: [
                try TargetDescription(name: "Application"),
                try TargetDescription(name: "Support"),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("Application") { _ in }
            try package.checkModule("Support") { _ in }
            diagnostics.check(
                diagnostic: """
                    executable product 'single' expects target 'Application' to be executable; use \
                    'executableTarget()' to declare the target as executable
                    """,
                severity: .error
            )
            diagnostics.check(
                diagnostic: """
                    executable product 'multiple' should have one executable target; use \
                    'executableTarget()' to declare a target as executable
                    """,
                severity: .error
            )
        }
    }

    @Test
    func testLibraryProductDiagnostics() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/MyLibrary/library.swift",
            "/Plugins/MyPlugin/plugin.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "MyPackage",
            products: [
                try ProductDescription(name: "MyLibrary", type: .library(.automatic), targets: ["MyLibrary", "MyPlugin"])
            ],
            targets: [
                try TargetDescription(name: "MyLibrary", type: .regular),
                try TargetDescription(name: "MyPlugin", type: .plugin, pluginCapability: .buildTool)
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { package, diagnostics in
            try package.checkModule("MyLibrary") { _ in }
            try package.checkModule("MyPlugin") { _ in }
            diagnostics.check(
                diagnostic: """
                    library product 'MyLibrary' should not contain plugin targets (it has 'MyPlugin')
                    """,
                severity: .error
            )
        }
    }


    @Test
    func testBadREPLPackage() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/exe/main.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Pkg",
            targets: [
                try TargetDescription(name: "exe"),
            ]
        )

        try PackageBuilderTester(manifest, createREPLProduct: true, in: fs) { package, diagnostics in
            try package.checkModule("exe") { _ in }
            package.checkProduct("exe") { _ in }
            diagnostics.check(
                diagnostic: "unable to synthesize a REPL product as there are no library targets in the package",
                severity: .error
            )
        }
    }

    @Test
    func testAsmIsIgnoredInV4_2Manifest() throws {
        // .s is not considered a valid source in 4.2 manifest.
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/lib/lib.s",
            "/Sources/lib/lib2.S",
            "/Sources/lib/lib.c",
            "/Sources/lib/include/lib.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v4_2,
            targets: [
                try TargetDescription(name: "lib", dependencies: []),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { module in
                module.checkSources(root: "/Sources/lib", paths: "lib.c")
            }
        }
    }

    @Test
    func testAsmInV5Manifest() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/lib/lib.s",
            "/Sources/lib/lib2.S",
            "/Sources/lib/lib.c",
            "/Sources/lib/include/lib.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Pkg",
            toolsVersion: .v5,
            targets: [
                try TargetDescription(name: "lib", dependencies: []),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { module in
                module.checkSources(root: "/Sources/lib", paths: "lib.c", "lib.s", "lib2.S")
            }
        }
    }

    @Test
    func testUnknownSourceFilesUnderDeclaredSourcesIgnoredInV5_2Manifest() throws {
        let lib: AbsolutePath = "/Sources/lib"

        // Files with unknown suffixes under declared sources are not considered valid sources in 5.2 manifest.
        let fs = InMemoryFileSystem(emptyFiles:
            lib.appending(components: "movie.mkv").pathString,
            lib.appending(components: "lib.c").pathString,
            lib.appending(components: "include", "lib.h").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_2,
            targets: [
                try TargetDescription(name: "lib", dependencies: [], path: "./Sources/lib", sources: ["."]),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { module in
                module.checkSources(root: lib.pathString, paths: "lib.c")
                module.check(includeDir: lib.appending(components: "include").pathString)
                module.check(moduleMapType: .umbrellaHeader(lib.appending(components: "include", "lib.h")))
            }
        }
    }

    @Test
    func testUnknownSourceFilesUnderDeclaredSourcesCompiledInV5_3Manifest() throws {
        let lib: AbsolutePath = "/Sources/lib"

        // Files with unknown suffixes under declared sources are treated as compilable in 5.3 manifest.
        let fs = InMemoryFileSystem(emptyFiles:
            lib.appending(components: "movie.mkv").pathString,
            lib.appending(components: "lib.c").pathString,
            lib.appending(components: "include", "lib.h").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5_3,
            targets: [
                try TargetDescription(name: "lib", dependencies: [], path: "./Sources/lib", sources: ["."]),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("lib") { module in
                module.checkSources(root: lib.pathString, paths: "movie.mkv", "lib.c")
                module.check(includeDir: lib.appending(components: "include").pathString)
                module.check(moduleMapType: .umbrellaHeader(lib.appending(components: "include", "lib.h")))
            }
        }
    }

    @Test
    func testBuildSettings() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/exe/main.swift",
            "/Sources/bar/bar.swift",
            "/Sources/cbar/barcpp.cpp",
            "/Sources/cbar/bar.c",
            "/Sources/cbar/include/bar.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5,
            targets: [
                try TargetDescription(
                    name: "cbar",
                    settings: [
                        .init(tool: .c, kind: .headerSearchPath("Sources/headers")),
                        .init(tool: .cxx, kind: .headerSearchPath("Sources/cppheaders")),

                        .init(tool: .c, kind: .define("CCC=2")),
                        .init(tool: .cxx, kind: .define("CXX")),
                        .init(tool: .cxx, kind: .define("RCXX"), condition: .init(config: "release")),

                        .init(tool: .c, kind: .unsafeFlags(["-Icfoo", "-L", "cbar"])),
                        .init(tool: .cxx, kind: .unsafeFlags(["-Icxxfoo", "-L", "cxxbar"])),
                    ]
                ),
                try TargetDescription(
                    name: "bar", dependencies: ["foo"],
                    settings: [
                        .init(tool: .swift, kind: .define("SOMETHING")),
                        .init(tool: .swift, kind: .define("LINUX"), condition: .init(platformNames: ["linux"])),
                        .init(tool: .swift, kind: .define("RLINUX"), condition: .init(platformNames: ["linux"], config: "release")),
                        .init(tool: .swift, kind: .define("DMACOS"), condition: .init(platformNames: ["macos"], config: "debug")),
                        .init(tool: .swift, kind: .unsafeFlags(["-Isfoo", "-L", "sbar"])),
                    ]
                ),
                try TargetDescription(
                    name: "exe", dependencies: ["bar"],
                    settings: [
                        .init(tool: .linker, kind: .linkedLibrary("sqlite3")),
                        .init(tool: .linker, kind: .linkedFramework("CoreData"), condition: .init(platformNames: ["ios"])),
                        .init(tool: .linker, kind: .unsafeFlags(["-Ilfoo", "-L", "lbar"])),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("cbar") { package in
                let scope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(scope.evaluate(.GCC_PREPROCESSOR_DEFINITIONS) == ["CCC=2", "CXX"])
                #expect(scope.evaluate(.HEADER_SEARCH_PATHS) == ["Sources/headers", "Sources/cppheaders"])
                #expect(scope.evaluate(.OTHER_CFLAGS) == ["-Icfoo", "-L", "cbar"])
                #expect(scope.evaluate(.OTHER_CPLUSPLUSFLAGS) == ["-Icxxfoo", "-L", "cxxbar"])

                let releaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(releaseScope.evaluate(.GCC_PREPROCESSOR_DEFINITIONS) == ["CCC=2", "CXX", "RCXX"])
            }

            try package.checkModule("bar") { package in
                let scope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .debug)
                )
                #expect(scope.evaluate(.SWIFT_ACTIVE_COMPILATION_CONDITIONS) == ["SOMETHING", "LINUX"])
                #expect(scope.evaluate(.OTHER_SWIFT_FLAGS) == ["-Isfoo", "-L", "sbar"])

                let rscope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .release)
                )
                #expect(rscope.evaluate(.SWIFT_ACTIVE_COMPILATION_CONDITIONS) == ["SOMETHING", "LINUX", "RLINUX"])

                let mscope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(mscope.evaluate(.SWIFT_ACTIVE_COMPILATION_CONDITIONS) == ["SOMETHING", "DMACOS"])
            }

            try package.checkModule("exe") { package in
                let scope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .debug)
                )
                #expect(scope.evaluate(.LINK_LIBRARIES) == ["sqlite3"])
                #expect(scope.evaluate(.OTHER_LDFLAGS) == ["-Ilfoo", "-L", "lbar"])
                #expect(scope.evaluate(.LINK_FRAMEWORKS) == [])
                #expect(scope.evaluate(.OTHER_SWIFT_FLAGS) == [])
                #expect(scope.evaluate(.OTHER_CFLAGS) == [])
                #expect(scope.evaluate(.OTHER_CPLUSPLUSFLAGS) == [])

                let mscope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .iOS, configuration: .debug)
                )
                #expect(mscope.evaluate(.LINK_LIBRARIES) == ["sqlite3"])
                #expect(mscope.evaluate(.LINK_FRAMEWORKS) == ["CoreData"])

            }

            package.checkProduct("exe")
        }
    }

    @Test
    func macroCanDeclareCSettings() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/MyMacro/MyMacro.swift",
            "/Sources/MyMacro/helper.c"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: try #require(ToolsVersion(string: "6.5.0")),
            targets: [
                try TargetDescription(
                    name: "MyMacro",
                    type: .macro,
                    settings: [
                        .init(tool: .c, kind: .define("MACRO_C_DEFINE")),
                        .init(tool: .cxx, kind: .define("MACRO_CXX_DEFINE")),
                        .init(tool: .c, kind: .headerSearchPath("Sources/MyMacro/shims")),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("MyMacro") { package in
                let scope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(scope.evaluate(.GCC_PREPROCESSOR_DEFINITIONS) == ["MACRO_C_DEFINE", "MACRO_CXX_DEFINE"])
                #expect(scope.evaluate(.HEADER_SEARCH_PATHS) == ["Sources/MyMacro/shims"])
            }
            package.checkProduct("MyMacro")
        }
    }

    @Test
    func bridgingHeaderBuildSetting() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/exe/main.swift",
            "/Sources/lib/lib.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "exe",
                    type: .executable,
                    settings: [
                        .init(tool: .swift, kind: .bridgingHeader("Bridging.h", .public)),
                    ]
                ),
                try TargetDescription(
                    name: "lib",
                    settings: [
                        .init(
                            tool: .swift,
                            kind: .bridgingHeader("Shims.h", .internal),
                            condition: .init(platformNames: ["macos"])
                        ),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("exe") { package in
                let scope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(scope.evaluate(.SWIFT_OBJC_BRIDGING_HEADER) == [AbsolutePath("/Sources/exe/Bridging.h").pathString])
                #expect(scope.evaluate(.SWIFT_BRIDGING_HEADER_IS_INTERNAL) == ["NO"])
            }

            try package.checkModule("lib") { package in
                let macOSScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macOSScope.evaluate(.SWIFT_OBJC_BRIDGING_HEADER) == [AbsolutePath("/Sources/lib/Shims.h").pathString])
                #expect(macOSScope.evaluate(.SWIFT_BRIDGING_HEADER_IS_INTERNAL) == ["YES"])

                let linuxScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .debug)
                )
                #expect(linuxScope.evaluate(.SWIFT_OBJC_BRIDGING_HEADER) == [])
                #expect(linuxScope.evaluate(.SWIFT_BRIDGING_HEADER_IS_INTERNAL) == [])
            }

            package.checkProduct("exe")
        }
    }

    @Test
    func bridgingHeaderInLibraryMustBeInternal() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Sources/lib/lib.swift")
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "lib",
                    settings: [.init(tool: .swift, kind: .bridgingHeader("Bridging.h", .public))]
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(
                diagnostic: .contains("library target 'lib' cannot use a bridging header with '.public' visibility"),
                severity: .error
            )
        }
    }

    @Test
    func bridgingHeaderMustNotBeInPublicHeadersDirectory() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/lib/lib.swift",
            "/Sources/lib/include/Public.h"
        )
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "lib",
                    settings: [.init(tool: .swift, kind: .bridgingHeader("include/Public.h", .internal))]
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(
                diagnostic: .contains("the bridging header must not be inside the target's public headers directory"),
                severity: .error
            )
        }
    }

    @Test
    func testAtMostOneBridgingHeader() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Sources/lib/lib.swift")
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "lib",
                    settings: [
                        .init(tool: .swift, kind: .bridgingHeader("A.h", .internal)),
                        .init(tool: .swift, kind: .bridgingHeader("B.h", .internal)),
                    ]
                ),
            ]
        )
        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(
                diagnostic: .contains("target 'lib' has more than one bridging header specified"),
                severity: .error
            )
        }
    }

    @Test
    func testEmptyUnsafeFlagsAreAllowed() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/foo.swift",
            "/Sources/bar/bar.cpp",
            "/Sources/bar/bar.c",
            "/Sources/bar/include/bar.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5,
            targets: [
                try TargetDescription(
                    name: "foo",
                    settings: [
                        .init(tool: .c, kind: .unsafeFlags([])),
                        .init(tool: .cxx, kind: .unsafeFlags([])),
                        .init(tool: .cxx, kind: .unsafeFlags([]), condition: .init(config: "release")),
                        .init(tool: .linker, kind: .unsafeFlags([])),
                    ]
                ),
                try TargetDescription(
                    name: "bar",
                    settings: [
                        .init(tool: .swift, kind: .unsafeFlags([]), condition: .init(platformNames: ["macos"], config: "debug")),
                        .init(tool: .linker, kind: .unsafeFlags([])),
                        .init(tool: .linker, kind: .unsafeFlags([]), condition: .init(platformNames: ["linux"])),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_CFLAGS) == [])
                #expect(macosDebugScope.evaluate(.OTHER_CPLUSPLUSFLAGS) == [])
                #expect(macosDebugScope.evaluate(.OTHER_LDFLAGS) == [])

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(macosReleaseScope.evaluate(.OTHER_CFLAGS) == [])
                #expect(macosReleaseScope.evaluate(.OTHER_CPLUSPLUSFLAGS) == [])
                #expect(macosReleaseScope.evaluate(.OTHER_LDFLAGS) == [])
            }

            try package.checkModule("bar") { package in
                let linuxDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .debug)
                )
                #expect(linuxDebugScope.evaluate(.OTHER_SWIFT_FLAGS) == [])
                #expect(linuxDebugScope.evaluate(.OTHER_LDFLAGS) == [])

                let linuxReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .release)
                )
                #expect(linuxReleaseScope.evaluate(.OTHER_SWIFT_FLAGS) == [])
                #expect(linuxReleaseScope.evaluate(.OTHER_LDFLAGS) == [])

                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS) == [])
                #expect(macosDebugScope.evaluate(.OTHER_LDFLAGS) == [])
            }
        }
    }

    @Test
    func testInvalidHeaderSearchPath() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/pkg/Sources/exe/main.swift"
        )

        let manifest1 = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5,
            targets: [
                try TargetDescription(
                    name: "exe",
                    settings: [
                        .init(tool: .c, kind: .headerSearchPath("/Sources/headers")),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest1, path: "/pkg", in: fs) { package, diagnostics in
            diagnostics.check(diagnostic: "invalid relative path '/Sources/headers'; relative path should not begin with '\(AbsolutePath.root)'", severity: .error)
        }

        let manifest2 = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5,
            targets: [
                try TargetDescription(
                    name: "exe",
                    settings: [
                        .init(tool: .c, kind: .headerSearchPath("../../..")),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest2, path: "/pkg", in: fs) { _, diagnostics in
            diagnostics.check(diagnostic: "invalid header search path '../../..'; header search path should not be outside the package root", severity: .error)
        }
    }

    @Test
    func testDuplicateTargetDependencies() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Foo/Sources/Foo/foo.swift",
            "/Foo/Sources/Foo2/foo.swift",
            "/Foo/Sources/Foo3/foo.swift",
            "/Foo/Sources/Qux/foo.swift",
            "/Bar/Sources/Bar/bar.swift",
            "/Bar/Sources/Bar2/bar.swift",
            "/Bar/Sources/Qux/bar.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v5,
            dependencies: [
                .localSourceControl(path: "/Bar", requirement: .upToNextMajor(from: "1.0.0")),
            ],
            targets: [
                try TargetDescription(
                    name: "Foo",
                    dependencies: [
                        // invalid - same target in package "Bar"
                        "Bar",
                        "Bar",

                        // invalid - same target in package "Bar"
                        "Bar2",
                        .product(name: "Bar2", package: "Bar"),

                        // invalid - same target in this package
                        "Foo2",
                        "Foo2",

                        // invalid - same target in this package
                        "Foo3",
                        .target(name: "Foo3"),

                        // valid - different packages
                        "Qux",
                        .product(name: "Qux", package: "Bar")
                    ]),
                try TargetDescription(name: "Foo2"),
                try TargetDescription(name: "Foo3"),
                try TargetDescription(name: "Qux")
            ],
            traits: []
        )

        try PackageBuilderTester(manifest, path: "/Foo", in: fs) { package, diagnostics in
            try package.checkModule("Foo")
            try package.checkModule("Foo2")
            try package.checkModule("Foo3")
            try package.checkModule("Qux")
            diagnostics.checkUnordered(
                diagnostic: "invalid duplicate target dependency declaration 'Bar' in target 'Foo' from package '\(package.packageIdentity)'",
                severity: .warning
            )
            diagnostics.checkUnordered(
                diagnostic: "invalid duplicate target dependency declaration 'Foo2' in target 'Foo' from package '\(package.packageIdentity)'",
                severity: .warning
            )
            diagnostics.checkUnordered(
                diagnostic: "invalid duplicate target dependency declaration 'Bar2' in target 'Foo' from package '\(package.packageIdentity)'",
                severity: .warning
            )
            diagnostics.checkUnordered(
                diagnostic: "invalid duplicate target dependency declaration 'Foo3' in target 'Foo' from package '\(package.packageIdentity)'",
                severity: .warning
            )
        }
    }

    @Test
    func testConditionalDependencies() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/main.swift",
            "/Sources/Bar/bar.swift",
            "/Sources/Baz/baz.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v5,
            dependencies: [
                .fileSystem(path: "/Biz"),
            ],
            targets: [
                try TargetDescription(
                    name: "Foo",
                    dependencies: [
                        .target(name: "Bar", condition: PackageConditionDescription(
                            platformNames: ["macos"],
                            config: nil
                        )),
                        .byName(name: "Baz", condition: PackageConditionDescription(
                            platformNames: [],
                            config: "debug"
                        )),
                        .product(name: "Biz", package: "Biz", condition: PackageConditionDescription(
                            platformNames: ["watchos", "ios"],
                            config: "release"
                        )),
                    ]
                ),
                try TargetDescription(name: "Bar"),
                try TargetDescription(name: "Baz"),
            ],
            traits: []
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            package.checkProduct("Foo")
            try package.checkModule("Bar")
            try package.checkModule("Baz")
            try package.checkModule("Foo") { target in
                target.check(dependencies: ["Bar", "Baz", "Biz"])

                target.checkDependency("Bar") { result in
                    result.checkConditions(satisfy: .init(platform: .macOS, configuration: .debug))
                    result.checkConditions(satisfy: .init(platform: .macOS, configuration: .release))
                    result.checkConditions(dontSatisfy: .init(platform: .watchOS, configuration: .release))
                }

                target.checkDependency("Baz") { result in
                    result.checkConditions(satisfy: .init(platform: .macOS, configuration: .debug))
                    result.checkConditions(satisfy: .init(platform: .linux, configuration: .debug))
                    result.checkConditions(dontSatisfy: .init(platform: .linux, configuration: .release))
                }

                target.checkDependency("Biz") { result in
                    result.checkConditions(satisfy: .init(platform: .watchOS, configuration: .release))
                    result.checkConditions(satisfy: .init(platform: .iOS, configuration: .release))
                    result.checkConditions(dontSatisfy: .init(platform: .linux, configuration: .release))
                    result.checkConditions(dontSatisfy: .init(platform: .iOS, configuration: .debug))
                }
            }
        }
    }

    @Test
    func testMissingDefaultLocalization() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Foo/Sources/Foo/foo.swift",
            "/Foo/Sources/Foo/Resources/en.lproj/Localizable.strings"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v5_3,
            targets: [
                try TargetDescription(name: "Foo", resources: [
                    .init(rule: .process(localization: .none), path: "Resources")
                ]),
            ]
        )

        try PackageBuilderTester(manifest, path: "/Foo", in: fs) { _, diagnostics in
            diagnostics.check(diagnostic: "manifest property 'defaultLocalization' not set; it is required in the presence of localized resources", severity: .error)
        }
    }

    @Test
    func testXcodeResources5_4AndEarlier() throws {
        // In SwiftTools 5.4 and earlier, supported xcbuild file types are supported by default.
        // Of course, modern file types such as xcstrings won't be supported here because those require a newer Swift tools version in general.

        let root: AbsolutePath = "/Foo"
        let foo = root.appending(components: "Sources", "Foo")

        let fs = InMemoryFileSystem(emptyFiles:
            foo.appending(components: "foo.swift").pathString,
            foo.appending(components: "Foo.xcassets").pathString,
            foo.appending(components: "Foo.xib").pathString,
            foo.appending(components: "Foo.xcdatamodel").pathString,
            foo.appending(components: "Foo.metal").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v5_3,
            targets: [
                try TargetDescription(name: "Foo"),
            ]
        )

        try PackageBuilderTester(manifest, path: root, in: fs) { result, diagnostics in
            try result.checkModule("Foo") { result in
                result.checkSources(sources: ["foo.swift"])
                result.checkResources(resources: [
                    foo.appending(components: "Foo.xib").pathString,
                    foo.appending(components: "Foo.xcdatamodel").pathString,
                    foo.appending(components: "Foo.xcassets").pathString,
                    foo.appending(components: "Foo.metal").pathString
                ])
            }
        }
    }

    @Test
    func testXcodeResources5_5AndLater() throws {
        // In SwiftTools 5.5 and later, xcbuild file types are only supported when explicitly passed via additionalFileRules.

        let root: AbsolutePath = "/Foo"
        let foo = root.appending(components: "Sources", "Foo")

        let fs = InMemoryFileSystem(emptyFiles:
            foo.appending(components: "foo.swift").pathString,
            foo.appending(components: "Foo.xcassets").pathString,
            foo.appending(components: "Foo.xcstrings").pathString,
            foo.appending(components: "Foo.xib").pathString,
            foo.appending(components: "Foo.xcdatamodel").pathString,
            foo.appending(components: "Foo.metal").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v5_9,
            targets: [
                try TargetDescription(name: "Foo"),
            ]
        )

        try PackageBuilderTester(manifest, path: root, supportXCBuildTypes: true, in: fs) { result, diagnostics in
            try result.checkModule("Foo") { result in
                result.checkSources(sources: ["foo.swift"])
                result.checkResources(resources: [
                    foo.appending(components: "Foo.xib").pathString,
                    foo.appending(components: "Foo.xcdatamodel").pathString,
                    foo.appending(components: "Foo.xcassets").pathString,
                    foo.appending(components: "Foo.xcstrings").pathString,
                    foo.appending(components: "Foo.metal").pathString
                ])
            }
        }
    }

    @Test
    func testXcodeResources6_0AndLater() throws {
        // In SwiftTools 6.0 and later, xcprivacy file types are only supported when explicitly passed via additionalFileRules.

        let root: AbsolutePath = "/Foo"
        let foo = root.appending(components: "Sources", "Foo")

        let fs = InMemoryFileSystem(emptyFiles:
            foo.appending(components: "foo.swift").pathString,
            foo.appending(components: "Foo.xcassets").pathString,
            foo.appending(components: "Foo.xcstrings").pathString,
            foo.appending(components: "Foo.xib").pathString,
            foo.appending(components: "Foo.xcdatamodel").pathString,
            foo.appending(components: "Foo.metal").pathString,
            foo.appending(components: "PrivacyInfo.xcprivacy").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v6_0,
            targets: [
                try TargetDescription(name: "Foo"),
            ]
        )

        try PackageBuilderTester(manifest, path: root, supportXCBuildTypes: true, in: fs) { result, diagnostics in
            try result.checkModule("Foo") { result in
                result.checkSources(sources: ["foo.swift"])
                result.checkResources(resources: [
                    foo.appending(components: "Foo.xib").pathString,
                    foo.appending(components: "Foo.xcdatamodel").pathString,
                    foo.appending(components: "Foo.xcassets").pathString,
                    foo.appending(components: "Foo.xcstrings").pathString,
                    foo.appending(components: "Foo.metal").pathString,
                    foo.appending(components: "PrivacyInfo.xcprivacy").pathString,
                ])
            }
        }
    }

    @Test
    func testXCPrivacyNoDiagnostics() throws {
        // In SwiftTools 6.0 and later, xcprivacy file types should not produce diagnostics messages when included
        // as resources and built with `swift build`.

        let root: AbsolutePath = "/Foo"
        let foo = root.appending(components: "Sources", "Foo")

        let fs = InMemoryFileSystem(emptyFiles:
            foo.appending(components: "foo.swift").pathString,
            foo.appending(components: "PrivacyInfo.xcprivacy").pathString
        )

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            toolsVersion: .v6_0,
            targets: [
                try TargetDescription(
                    name: "Foo",
                    resources: [.init(rule: .copy, path: "PrivacyInfo.xcprivacy")]
                ),
            ]
        )

        try PackageBuilderTester(manifest, path: root, supportXCBuildTypes: false, in: fs) { result, diagnostics in
            try result.checkModule("Foo") { result in
                result.checkSources(sources: ["foo.swift"])
                result.checkResources(resources: [
                    foo.appending(components: "PrivacyInfo.xcprivacy").pathString,
                ])
            }

            diagnostics.checkIsEmpty()
        }
    }

    @Test(
        .tags(
            .Feature.Snippets,
        ),
    )
    func testSnippetsLinkProductLibraries() throws {
        let root = AbsolutePath("/Foo")
        let internalSourcesDir = root.appending(components: "Sources", "Internal")
        let productSourcesDir = root.appending(components: "Sources", "Product")
        let snippetsDir = root.appending(components: "Snippets")
        let fs = InMemoryFileSystem(emptyFiles:
                                        internalSourcesDir.appending("Internal.swift").pathString,
            productSourcesDir.appending("Product.swift").pathString,
            snippetsDir.appending("ASnippet.swift").pathString)

        let manifest = Manifest.createRootManifest(
            displayName: "Foo", toolsVersion: .v5_7,
            products: [
                try ProductDescription(name: "Product", type: .library(.automatic), targets: ["Product"])
            ],
            targets: [
                try TargetDescription(name: "Internal"),
                try TargetDescription(name: "Product"),
            ])

        try PackageBuilderTester(manifest, path: root, in: fs) { result, diagnostics in
            result.checkProduct("Product") { product in
                product.check(type: .library(.automatic), targets: ["Product"])
            }
            result.checkProduct("ASnippet") { aSnippet in
                aSnippet.check(type: .snippet, targets: ["ASnippet"])
            }
            try result.checkModule("Internal") { foo in
                foo.checkSources(sources: ["Internal.swift"])
            }
            try result.checkModule("Product") { foo in
                foo.checkSources(sources: ["Product.swift"])
            }
            try result.checkModule("ASnippet") { aSnippet in
                aSnippet.checkSources(sources: ["ASnippet.swift"])
                aSnippet.check(targetDependencies: ["Product"])
            }
        }
    }

    @Test
    func testCustomPlatformInConditionals() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Sources/Foo/Best.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            path: .root,
            targets: [
                try TargetDescription(
                    name: "Foo",
                    settings: [
                        .init(tool: .swift, kind: .define("YOLO"), condition: .init(platformNames: ["bestOS"])),
                    ]
                )
            ]
        )

        var assignment = BuildSettings.Assignment()
        assignment.values = ["YOLO"]
        assignment.conditions = [PackageCondition(platforms: [.custom(name: "bestOS", oldestSupportedVersion: .unknown)])]

        var versionAssignment = BuildSettings.Assignment(default: true)
        versionAssignment.values = ["4"]

        var settings = BuildSettings.AssignmentTable()
        settings.add(assignment, for: .SWIFT_ACTIVE_COMPILATION_CONDITIONS)
        settings.add(versionAssignment, for: .SWIFT_VERSION)

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(c99name: "Foo", type: .library)
                module.check(buildSettings: settings)
            }
        }
    }

    @Test
    func testAnyAppleOSInConditionals() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Sources/Foo/Foo.swift")

        let manifest = Manifest.createRootManifest(
            displayName: "Foo",
            path: .root,
            targets: [
                try TargetDescription(
                    name: "Foo",
                    settings: [
                        .init(tool: .swift, kind: .define("APPLE"), condition: .init(platformNames: ["anyappleos"])),
                        .init(tool: .swift, kind: .define("APPLE_OR_LINUX"), condition: .init(platformNames: ["linux", "anyappleos", "macos"])),
                    ]
                )
            ]
        )

        var appleAssignment = BuildSettings.Assignment()
        appleAssignment.values = ["APPLE"]
        appleAssignment.conditions = [PackageCondition(platforms: [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS])]

        var appleOrLinuxAssignment = BuildSettings.Assignment()
        appleOrLinuxAssignment.values = ["APPLE_OR_LINUX"]
        appleOrLinuxAssignment.conditions = [PackageCondition(platforms: [.linux, .macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS])]

        var versionAssignment = BuildSettings.Assignment(default: true)
        versionAssignment.values = ["4"]

        var settings = BuildSettings.AssignmentTable()
        settings.add(appleAssignment, for: .SWIFT_ACTIVE_COMPILATION_CONDITIONS)
        settings.add(appleOrLinuxAssignment, for: .SWIFT_ACTIVE_COMPILATION_CONDITIONS)
        settings.add(versionAssignment, for: .SWIFT_VERSION)

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(c99name: "Foo", type: .library)
                module.check(buildSettings: settings)
            }
        }
    }

    @Test
    func testSwiftLanguageVersionPerTarget() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/foo.swift",
            "/Sources/bar/bar.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v5,
            targets: [
                try TargetDescription(
                    name: "foo",
                    settings: [
                        .init(tool: .swift, kind: .swiftLanguageMode(.v5))
                    ]
                ),
                try TargetDescription(
                    name: "bar",
                    settings: [
                        .init(tool: .swift, kind: .swiftLanguageMode(.v3), condition: .init(platformNames: ["linux"])),
                        .init(tool: .swift, kind: .swiftLanguageMode(.v4), condition: .init(platformNames: ["macos"], config: "debug"))
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.SWIFT_VERSION) == ["5"])

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(macosReleaseScope.evaluate(.SWIFT_VERSION) == ["5"])
            }

            try package.checkModule("bar") { package in
                let linuxDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .debug)
                )
                #expect(linuxDebugScope.evaluate(.SWIFT_VERSION) == ["3"])

                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.SWIFT_VERSION) == ["4"])

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(macosReleaseScope.evaluate(.SWIFT_VERSION) == ["5"])
            }
        }
    }

    @Test
    func testSwiftWarningControlFlags() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo/foo.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "foo",
                    settings: [
                        .init(tool: .swift, kind: .treatAllWarnings(.error), condition: .init(config: "release")),
                        .init(tool: .swift, kind: .treatAllWarnings(.warning), condition: .init(config: "debug")),
                        .init(tool: .swift, kind: .treatWarning("DeprecatedDeclaration", .error), condition: .init(config: "release")),
                        .init(tool: .swift, kind: .treatWarning("DeprecatedDeclaration", .warning), condition: .init(config: "debug")),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("foo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(
                    macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS) ==
                    ["-no-warnings-as-errors", "-Wwarning", "DeprecatedDeclaration"]
                )

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(
                    macosReleaseScope.evaluate(.OTHER_SWIFT_FLAGS) ==
                    ["-warnings-as-errors", "-Werror", "DeprecatedDeclaration"]
                )
            }
        }
    }

    @Test
    func testCWarningControlFlags() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/cfoo/foo.c",
            "/Sources/cfoo/include/cfoo.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "cfoo",
                    settings: [
                        .init(tool: .c, kind: .treatAllWarnings(.error), condition: .init(config: "release")),
                        .init(tool: .c, kind: .treatAllWarnings(.warning), condition: .init(config: "debug")),
                        .init(tool: .c, kind: .treatWarning("deprecated-declarations", .error), condition: .init(config: "release")),
                        .init(tool: .c, kind: .treatWarning("deprecated-declarations", .warning), condition: .init(config: "debug")),
                    ]
                )
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("cfoo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(
                    macosDebugScope.evaluate(.OTHER_CFLAGS) ==
                    ["-Wno-error", "-Wno-error=deprecated-declarations"]
                )

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(
                    macosReleaseScope.evaluate(.OTHER_CFLAGS) ==
                    ["-Werror", "-Werror=deprecated-declarations"]
                )
            }
        }
    }

    @Test
    func testCXXWarningControlFlags() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/cxxfoo/foo.cpp",
            "/Sources/cxxfoo/include/cxxfoo.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "cxxfoo",
                    settings: [
                        .init(tool: .cxx, kind: .treatAllWarnings(.error), condition: .init(config: "release")),
                        .init(tool: .cxx, kind: .treatAllWarnings(.warning), condition: .init(config: "debug")),
                        .init(tool: .cxx, kind: .treatWarning("deprecated-declarations", .error), condition: .init(config: "release")),
                        .init(tool: .cxx, kind: .treatWarning("deprecated-declarations", .warning), condition: .init(config: "debug")),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("cxxfoo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(
                    macosDebugScope.evaluate(.OTHER_CPLUSPLUSFLAGS) ==
                    ["-Wno-error", "-Wno-error=deprecated-declarations"]
                )

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(
                    macosReleaseScope.evaluate(.OTHER_CPLUSPLUSFLAGS) ==
                    ["-Werror", "-Werror=deprecated-declarations"]
                )
            }
        }
    }

    @Test
    func testCWarningEnableDisable() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/cfoo/foo.c",
            "/Sources/cfoo/include/cfoo.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "cfoo",
                    settings: [
                        .init(tool: .c, kind: .enableWarning("implicit-fallthrough"), condition: .init(config: "debug")),
                        .init(tool: .c, kind: .disableWarning("unused-parameter"), condition: .init(config: "release")),
                    ]
                )
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("cfoo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(
                    macosDebugScope.evaluate(.OTHER_CFLAGS) ==
                    ["-Wimplicit-fallthrough"]
                )

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(
                    macosReleaseScope.evaluate(.OTHER_CFLAGS) ==
                    ["-Wno-unused-parameter"]
                )
            }
        }
    }

    @Test
    func testCXXWarningEnableDisable() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/cxxfoo/foo.cpp",
            "/Sources/cxxfoo/include/cxxfoo.h"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "cxxfoo",
                    settings: [
                        .init(tool: .cxx, kind: .enableWarning("implicit-fallthrough"), condition: .init(config: "debug")),
                        .init(tool: .cxx, kind: .disableWarning("unused-parameter"), condition: .init(config: "release")),
                    ]
                )
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("cxxfoo") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(
                    macosDebugScope.evaluate(.OTHER_CPLUSPLUSFLAGS) ==
                    ["-Wimplicit-fallthrough"]
                )

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(
                    macosReleaseScope.evaluate(.OTHER_CPLUSPLUSFLAGS) ==
                    ["-Wno-unused-parameter"]
                )
            }
        }
    }

    @Test
    func testDefaultIsolationPerTarget() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/A/a.swift",
            "/Sources/B/b.swift"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "A",
                    settings: [
                        .init(tool: .swift, kind: .defaultIsolation(.MainActor))
                    ]
                ),
                try TargetDescription(
                    name: "B",
                    settings: [
                        .init(tool: .swift, kind: .defaultIsolation(.nonisolated), condition: .init(platformNames: ["linux"])),
                        .init(tool: .swift, kind: .defaultIsolation(.MainActor), condition: .init(platformNames: ["macos"], config: "debug"))
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("A") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor"))

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(macosReleaseScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(macosReleaseScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor"))

            }

            try package.checkModule("B") { package in
                let linuxDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .linux, configuration: .debug)
                )
                #expect(linuxDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(linuxDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("nonisolated"))

                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor"))

                let macosReleaseScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .release)
                )
                #expect(!macosReleaseScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation") ||
                        !macosReleaseScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor"))

            }
        }
    }

    @Test
    func testArtifactBundleAsNormalTargetError() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/foo.artifactbundle/info.json",
            "/Sources/foo.artifactbundle/libfoo.a"
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            targets: [
                try TargetDescription(
                    name: "foo",
                    path: "Sources/foo.artifactbundle"
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { _, diagnostics in
            diagnostics.check(
                diagnostic: "target 'foo' cannot point to an artifact bundle; use '.binaryTarget' instead",
                severity: .error
            )
        }
    }

    @Test
    func defaultSwiftSettingsApplied() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/A/a.swift",
            "/Sources/B/b.swift",
            "/Sources/C/c.swift",
            "/Sources/D/d.swift",
        )

        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            defaultSettings: [
                .init(tool: .swift, kind: .defaultIsolation(.MainActor))
            ],
            toolsVersion: .v6_2,
            targets: [
                try TargetDescription(
                    name: "A",
                    // this must be explicit when using the TargetDescription API
                    explicitSettings: .none
                ),
                try TargetDescription(
                    name: "B",
                    settings: [
                        .init(tool: .swift, kind: .defaults),
                    ],
                ),
                try TargetDescription(
                    name: "C",
                ),
                try TargetDescription(
                    name: "D",
                    settings: [
                        .init(tool: .swift, kind: .defaultIsolation(.nonisolated)),
                    ]
                ),
            ]
        )

        try PackageBuilderTester(manifest, in: fs) { package, _ in
            try package.checkModule("A") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor"))
            }

            try package.checkModule("B") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor"))
            }

            try package.checkModule("C") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation") == false)
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor") == false)
            }

            try package.checkModule("D") { package in
                let macosDebugScope = BuildSettings.Scope(
                    package.target.buildSettings,
                    environment: BuildEnvironment(platform: .macOS, configuration: .debug)
                )
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("-default-isolation"))
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("nonisolated"))
                #expect(macosDebugScope.evaluate(.OTHER_SWIFT_FLAGS).contains("MainActor") == false)
            }
        }
    }

    /// Creates a package with a target that uses plugins with host, trait, and platform filters.
    private func conditionalPluginUsagePackage() throws -> (Manifest, InMemoryFileSystem) {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/foo.swift",
            "/Plugins/MacPlugin/plugin.swift",
            "/Plugins/LinuxPlugin/plugin.swift",
            "/Plugins/LintPlugin/plugin.swift",
            "/Plugins/IOSPlugin/plugin.swift"
        )
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .vNext,
            targets: [
                try TargetDescription(
                    name: "Foo",
                    pluginUsages: [
                        .plugin(name: "MacPlugin", package: nil, condition: .init(hostPlatformNames: ["macos"])),
                        .plugin(name: "LinuxPlugin", package: nil, condition: .init(hostPlatformNames: ["linux"])),
                        .plugin(name: "LintPlugin", package: nil, condition: .init(traits: ["Lint"])),
                        .plugin(name: "IOSPlugin", package: nil, condition: .init(platformNames: ["ios"])),
                    ]
                ),
                try TargetDescription(name: "MacPlugin", type: .plugin, pluginCapability: .buildTool),
                try TargetDescription(name: "LinuxPlugin", type: .plugin, pluginCapability: .buildTool),
                try TargetDescription(name: "LintPlugin", type: .plugin, pluginCapability: .buildTool),
                try TargetDescription(name: "IOSPlugin", type: .plugin, pluginCapability: .buildTool),
            ],
            traits: ["Lint"]
        )
        return (manifest, fs)
    }

    @Test
    func conditionalPluginUsageHostAndTraitFilters() throws {
        let (manifest, fs) = try conditionalPluginUsagePackage()

        // A plugin usage whose host or trait filter does not match is not part of the package graph.
        try PackageBuilderTester(manifest, hostPlatform: .linux, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(targetDependencies: ["LinuxPlugin", "IOSPlugin"])
            }
            for plugin in ["MacPlugin", "LinuxPlugin", "LintPlugin", "IOSPlugin"] {
                try package.checkModule(plugin)
            }
        }

        try PackageBuilderTester(manifest, enabledTraits: ["Lint"], hostPlatform: .macOS, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(targetDependencies: ["MacPlugin", "LintPlugin", "IOSPlugin"])
            }
            for plugin in ["MacPlugin", "LinuxPlugin", "LintPlugin", "IOSPlugin"] {
                try package.checkModule(plugin)
            }
        }
    }

    @Test
    func conditionalPluginUsageDefaultTraits() throws {
        // `[]` disables all traits. `.defaults` enables the default traits, and the traits that they enable.
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/foo.swift",
            "/Plugins/LintPlugin/plugin.swift"
        )
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .vNext,
            targets: [
                try TargetDescription(
                    name: "Foo",
                    pluginUsages: [
                        .plugin(name: "LintPlugin", package: nil, condition: .init(traits: ["Lint"])),
                    ]
                ),
                try TargetDescription(name: "LintPlugin", type: .plugin, pluginCapability: .buildTool),
            ],
            traits: [.init(name: "default", enabledTraits: ["Lint"]), "Lint"]
        )

        try PackageBuilderTester(manifest, enabledTraits: .defaults, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(targetDependencies: ["LintPlugin"])
            }
            try package.checkModule("LintPlugin")
        }

        try PackageBuilderTester(manifest, enabledTraits: [], in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(targetDependencies: [])
            }
            try package.checkModule("LintPlugin")
        }
    }

    @Test
    func hostFilterOnTargetDependencies() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/Foo/foo.swift",
            "/Sources/MacOnly/mac.swift",
            "/Sources/LinuxOnly/linux.swift",
            "/Sources/Shared/shared.swift"
        )
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .vNext,
            targets: [
                try TargetDescription(
                    name: "Foo",
                    dependencies: [
                        .target(name: "MacOnly", condition: .init(hostPlatformNames: ["macos"])),
                        .byName(name: "LinuxOnly", condition: .init(hostPlatformNames: ["linux"])),
                        .target(name: "Shared", condition: .init(platformNames: ["ios"], hostPlatformNames: ["macos", "linux"])),
                    ]
                ),
                try TargetDescription(name: "MacOnly"),
                try TargetDescription(name: "LinuxOnly"),
                try TargetDescription(name: "Shared"),
            ]
        )

        // A dependency whose host filter does not match is not part of the package graph.
        try PackageBuilderTester(manifest, hostPlatform: .linux, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(targetDependencies: ["LinuxOnly", "Shared"])
                // The platform filter stays on the dependency, because it applies for each build.
                module.checkDependency("Shared") { dependency in
                    dependency.checkConditions(satisfy: .init(platform: .iOS))
                    dependency.checkConditions(dontSatisfy: .init(platform: .linux))
                }
            }
            for module in ["MacOnly", "LinuxOnly", "Shared"] {
                try package.checkModule(module)
            }
        }

        try PackageBuilderTester(manifest, hostPlatform: .windows, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.check(targetDependencies: [])
            }
            for module in ["MacOnly", "LinuxOnly", "Shared"] {
                try package.checkModule(module)
            }
        }
    }

    @Test
    func excludedEdgesDoNotCauseCycles() throws {
        let fs = InMemoryFileSystem(emptyFiles:
            "/Sources/A/a.swift",
            "/Sources/B/b.swift",
            "/Plugins/P/plugin.swift"
        )
        // Each edge from A is excluded on a Windows host: B by the host filter, and P by the host filter.
        // B and P depend back on A, so the edges would make cycles on a macOS host.
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .vNext,
            targets: [
                try TargetDescription(
                    name: "A",
                    dependencies: [.target(name: "B", condition: .init(hostPlatformNames: ["macos"]))],
                    pluginUsages: [.plugin(name: "P", package: nil, condition: .init(hostPlatformNames: ["macos"]))]
                ),
                try TargetDescription(name: "B", dependencies: ["A"]),
                try TargetDescription(name: "P", dependencies: ["A"], type: .plugin, pluginCapability: .buildTool),
            ]
        )

        // The excluded edges are not part of the package graph, so there is no cycle.
        try PackageBuilderTester(manifest, hostPlatform: .windows, in: fs) { package, _ in
            try package.checkModule("A") { module in
                module.check(targetDependencies: [])
            }
            try package.checkModule("B")
            try package.checkModule("P")
        }

        // On a matching host, the edges exist, and the cycle is an error.
        try PackageBuilderTester(manifest, hostPlatform: .macOS, in: fs) { _, diagnostics in
            diagnostics.check(diagnostic: .contains("cyclic dependency declaration found"), severity: .error)
        }
    }

    @Test
    func excludedTraitPluginUsageDoesNotCauseCycle() throws {
        let fs = InMemoryFileSystem(emptyFiles: "/Sources/A/a.swift", "/Plugins/P/plugin.swift")
        let manifest = Manifest.createRootManifest(
            displayName: "pkg",
            toolsVersion: .vNext,
            targets: [
                try TargetDescription(name: "A", pluginUsages: [.plugin(name: "P", package: nil, condition: .init(traits: ["Lint"]))]),
                try TargetDescription(name: "P", dependencies: ["A"], type: .plugin, pluginCapability: .buildTool),
            ],
            traits: ["Lint"]
        )

        // The trait is off, so the plugin usage is not part of the package graph.
        try PackageBuilderTester(manifest, enabledTraits: [], in: fs) { package, _ in
            try package.checkModule("A") { module in
                module.check(targetDependencies: [])
            }
            try package.checkModule("P")
        }
    }

    @Test
    func conditionalPluginUsagePlatformFilter() throws {
        let (manifest, fs) = try conditionalPluginUsagePackage()

        // A platform filter stays on the dependency, because it applies for each build.
        try PackageBuilderTester(manifest, hostPlatform: .macOS, in: fs) { package, _ in
            try package.checkModule("Foo") { module in
                module.checkDependency("IOSPlugin") { dependency in
                    dependency.checkConditions(satisfy: .init(platform: .iOS))
                    dependency.checkConditions(dontSatisfy: .init(platform: .macOS))
                }
                module.checkDependency("MacPlugin") { dependency in
                    // The host filter is not a condition on the dependency.
                    dependency.checkConditions(satisfy: .init(platform: .iOS))
                    dependency.checkConditions(satisfy: .init(platform: .linux))
                }
            }
            for plugin in ["MacPlugin", "LinuxPlugin", "LintPlugin", "IOSPlugin"] {
                try package.checkModule(plugin)
            }
        }
    }
}

final class PackageBuilderTester {
    private enum Result {
        case package(PackageModel.Package)
        case error(String)
    }

    // the package identity
    public let packageIdentity: PackageIdentity

    /// Contains the result produced by PackageBuilder.
    private let result: Result

    /// Contains the targets which have not been checked yet.
    private var uncheckedModules: Set<PackageModel.Module> = []

    /// Contains the products which have not been checked yet.
    private var uncheckedProducts: Set<PackageModel.Product> = []

    @discardableResult
    init(
        _ manifest: Manifest,
        path: AbsolutePath = .root,
        binaryArtifacts: [String: BinaryArtifact] = [:],
        shouldCreateMultipleTestProducts: Bool = false,
        createREPLProduct: Bool = false,
        supportXCBuildTypes: Bool = false,
        enabledTraits: EnabledTraits = [],
        hostPlatform: PackageModel.Platform = .host,
        in fs: FileSystem,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: (PackageBuilderTester, DiagnosticsTestResult) throws -> Void
    ) throws {
        self.packageIdentity = PackageIdentity(urlString: manifest.packageLocation)
        let observability = ObservabilitySystem.makeForTesting()
        do {
            // FIXME: We should allow customizing root package boolean.
            let builder = PackageBuilder(
                identity: self.packageIdentity,
                manifest: manifest,
                productFilter: .everything,
                path: path,
                additionalFileRules: supportXCBuildTypes ? FileRuleDescription.xcbuildFileTypes : FileRuleDescription.swiftpmFileTypes,
                binaryArtifacts: binaryArtifacts,
                shouldCreateMultipleTestProducts: shouldCreateMultipleTestProducts,
                warnAboutImplicitExecutableTargets: true,
                createREPLProduct: createREPLProduct,
                fileSystem: fs,
                observabilityScope: observability.topScope,
                enabledTraits: enabledTraits,
                hostPlatform: hostPlatform
            )
            let loadedPackage = try builder.construct()
            self.result = .package(loadedPackage)
            uncheckedModules = Set(loadedPackage.modules)
            uncheckedProducts = Set(loadedPackage.products)
        } catch {
            let errorString = String(describing: error)
            self.result = .error(errorString)
            observability.topScope.emit(error)
        }

        try expectDiagnostics(observability.diagnostics, sourceLocation: sourceLocation) { diagnostics in
            try body(self, diagnostics)
        }

        validateCheckedModules(sourceLocation: sourceLocation)
    }

    private func validateCheckedModules(sourceLocation: SourceLocation = #_sourceLocation) {
        if !uncheckedModules.isEmpty {
            Issue.record("Unchecked targets: \(uncheckedModules)", sourceLocation: sourceLocation)
        }

        if !uncheckedProducts.isEmpty {
            Issue.record("Unchecked products: \(uncheckedProducts)", sourceLocation: sourceLocation)
        }
    }

    func checkPredefinedPaths(target: AbsolutePath, testTarget: AbsolutePath, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .package(let package) = result else {
            Issue.record("Expected package did not load \(self)", sourceLocation: sourceLocation)
            return
        }
        #expect(target == package.targetSearchPath, sourceLocation: sourceLocation)
        #expect(testTarget == package.testTargetSearchPath, sourceLocation: sourceLocation)
    }

    func checkModule(_ name: String, sourceLocation: SourceLocation = #_sourceLocation, _ body: ((ModuleResult) throws -> Void)? = nil) throws {
        guard case .package(let package) = result else {
            Issue.record("Expected package did not load \(self)", sourceLocation: sourceLocation)
            return
        }
        guard let target = package.modules.first(where: {$0.name == name}) else {
            Issue.record("Module: \(name) not found", sourceLocation: sourceLocation)
            return
        }
        uncheckedModules.remove(target)
        try body?(ModuleResult(target))
    }

    func checkProduct(_ name: String, sourceLocation: SourceLocation = #_sourceLocation, _ body: ((ProductResult) -> Void)? = nil) {
        guard case .package(let package) = result else {
            Issue.record("Expected package did not load \(self)", sourceLocation: sourceLocation)
            return
        }
        let foundProducts = package.products.filter{$0.name == name}
        guard foundProducts.count == 1 else {
            Issue.record("Couldn't get the product: \(name). Found products \(foundProducts)", sourceLocation: sourceLocation)
            return
        }
        uncheckedProducts.remove(foundProducts[0])
        body?(ProductResult(foundProducts[0]))
    }

    final class ProductResult {
        private let product: PackageModel.Product

        init(_ product: PackageModel.Product) {
            self.product = product
        }

        func check(type: PackageModel.ProductType, targets: [String], sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(product.type == type, sourceLocation: sourceLocation)
            #expect(product.modules.map{$0.name}.sorted() == targets.sorted(), sourceLocation: sourceLocation)
        }

        func check(testEntryPointPath: String?, sourceLocation: SourceLocation = #_sourceLocation) {
            let expectedPath = testEntryPointPath.map({ try! AbsolutePath(validating: $0) })
            #expect(product.testEntryPointPath == expectedPath, sourceLocation: sourceLocation)
        }
    }

    final class ModuleResult {
        let target: PackageModel.Module

        fileprivate init(_ target: PackageModel.Module) {
            self.target = target
        }

        func check(includeDir: String, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let target as ClangModule = target else {
                Issue.record("Include directory is being checked on a non clang target", sourceLocation: sourceLocation)
                return
            }
            #expect(target.includeDir.pathString == includeDir, sourceLocation: sourceLocation)
        }

        func check(moduleMapType: ModuleMapType, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let target as ClangModule = target else {
                Issue.record("Module map type is being checked on a non-Clang target", sourceLocation: sourceLocation)
                return
            }
            #expect(target.moduleMapType == moduleMapType, sourceLocation: sourceLocation)
        }

        func check(c99name: String? = nil, type: PackageModel.Module.Kind? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
            if let c99name {
                #expect(target.c99name == c99name, sourceLocation: sourceLocation)
            }
            if let type {
                #expect(target.type == type, sourceLocation: sourceLocation)
            }
        }

        func checkSources(root: String? = nil, sources paths: [String], sourceLocation: SourceLocation = #_sourceLocation) {
            if let root {
                let expectedRoot = try! AbsolutePath(validating: root)
                #expect(target.sources.root == expectedRoot, sourceLocation: sourceLocation)
            }
            let sources = Set(self.target.sources.relativePaths.map({ $0.pathString }))
            #expect(sources == Set(paths), "unexpected source files in \(target.name)", sourceLocation: sourceLocation)
        }

        func checkSources(root: String? = nil, paths: String..., sourceLocation: SourceLocation = #_sourceLocation) {
            checkSources(root: root, sources: paths, sourceLocation: sourceLocation)
        }

        func checkResources(resources: [String], sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(Set(resources) == Set(self.target.resources.map{ $0.path.pathString }), "unexpected resource files in \(target.name)", sourceLocation: sourceLocation)
        }

        func check(targetDependencies depsToCheck: [String], sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(Set(depsToCheck) == Set(target.dependencies.compactMap { $0.module?.name }), "unexpected dependencies in \(target.name)", sourceLocation: sourceLocation)
        }

        func check(
            productDependencies depsToCheck: [Module.ProductReference],
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            let productDependencies = target.dependencies.compactMap { $0.product }
            guard depsToCheck.count == productDependencies.count else {
                Issue.record("Incorrect product dependencies", sourceLocation: sourceLocation)
                return
            }
            for (idx, element) in depsToCheck.enumerated() {
                let rhs = productDependencies[idx]
                guard element.name == rhs.name && element.package == rhs.package else {
                    Issue.record("Incorrect product dependencies", sourceLocation: sourceLocation)
                    return
                }
            }
        }

        func check(dependencies: [String], sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(
                Set(dependencies) == Set(target.dependencies.map({ $0.name })),
                "unexpected dependencies in \(target.name)",
                sourceLocation: sourceLocation
            )
        }

        func checkDependency(
            _ name: String,
            sourceLocation: SourceLocation = #_sourceLocation,
            _ body: (ModuleDependencyResult) -> Void
        ) {
            guard let dependency = target.dependencies.first(where: { $0.name == name }) else {
                Issue.record("Module: \(name) not found", sourceLocation: sourceLocation)
                return
            }
            body(ModuleDependencyResult(dependency))
        }

        func check(swiftVersion: String, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let swiftTarget as SwiftModule = target else {
                Issue.record("\(target) is not a swift target", sourceLocation: sourceLocation)
                return
            }
            guard let versionAssignments = swiftTarget.buildSettings.assignments[.SWIFT_VERSION]?
                .filter { $0.conditions.isEmpty }.flatMap(\.values) else {
                    Issue.record("\(target) has no version assignments", sourceLocation: sourceLocation)
                    return
                }
            #expect(versionAssignments.contains(swiftVersion) != nil, sourceLocation: sourceLocation)
        }

        func check(pluginCapability: PluginCapability, sourceLocation: SourceLocation = #_sourceLocation) {
            guard case let target as PluginModule = target else {
                Issue.record("Plugin capability is being checked on a target", sourceLocation: sourceLocation)
                return
            }
            #expect(target.capability == pluginCapability, sourceLocation: sourceLocation)
        }

        func check(buildSettings: PackageModel.BuildSettings.AssignmentTable, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(target.buildSettings.assignments == buildSettings.assignments, sourceLocation: sourceLocation)
        }
    }

    final class ModuleDependencyResult {
        let dependency: PackageModel.Module.Dependency

        fileprivate init(_ dependency: PackageModel.Module.Dependency) {
            self.dependency = dependency
        }

        func checkConditions(satisfy environment: BuildEnvironment, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(dependency.conditions.allSatisfy { $0.satisfies(environment) }, sourceLocation: sourceLocation)
        }

        func checkConditions(
            dontSatisfy environment: BuildEnvironment,
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            #expect(!dependency.conditions.allSatisfy { $0.satisfies(environment) }, sourceLocation: sourceLocation)
        }
    }
}
