//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import Build
import Commands
import SPMBuildCore

@_spi(SwiftPMInternal)
import DriverSupport

import Foundation
import PackageModel
import SourceControl
import _InternalTestSupport
import Workspace
import Testing

extension Trait where Self == Testing.ConditionTrait {
    static var requiresAPIDigester: Self {
        enabled("This test requires a toolchain with swift-api-digester") {
            (try? UserToolchain.default.getSwiftAPIDigester()) != nil && ProcessInfo.hostOperatingSystem != .windows
        }
    }
}

@Suite(
    .serializedIfOnWindows,
    .tags(
        .FunctionalArea.APIDiff,
    ),
)
struct APIDiffTests {
    @discardableResult
    private func execute(
        _ args: [String],
        packagePath: AbsolutePath? = nil,
        env: Environment? = nil,
        buildSystem: BuildSystemProvider.Kind
    ) async throws -> (stdout: String, stderr: String) {
        var environment = env ?? [:]
        // don't ignore local packages when caching
        environment["SWIFTPM_TESTS_PACKAGECACHE"] = "1"
        return try await executeSwiftPackage(
            packagePath,
            extraArgs: args,
            env: environment,
            buildSystem: buildSystem
        )
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testInvokeAPIDiffDigester(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Foo")
            // Overwrite the existing decl.
            try localFileSystem.writeFileContents(
                packageRoot.appending("Foo.swift"),
                string: "public let foo = 42"
            )
            await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                #expect(!error.stdout.isEmpty)
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testSimpleAPIDiff(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Foo")
            // Overwrite the existing decl.
            try localFileSystem.writeFileContents(
                packageRoot.appending("Foo.swift"),
                string: "public let foo = 42"
            )
            await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                #expect(error.stdout.contains("1 breaking change detected in Foo"))
                #expect(error.stdout.contains("💔 API breakage: func foo() has been removed"))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testSimpleAPIDiffQuiet(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Foo")
            // Overwrite the existing decl.
            try localFileSystem.writeFileContents(
                packageRoot.appending("Foo.swift"),
                string: "public let foo = 42"
            )
            await expectThrowsCommandExecutionError(try await execute(["--quiet", "diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                #expect(error.stdout.contains("1 breaking change detected in Foo"))
                #expect(error.stdout.contains("func foo() has been removed"))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8926", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testMultiTargetAPIDiff(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Baz", "Baz.swift"),
                string: #"public func baz() -> String { "hello, world!" }"#
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Qux", "Qux.swift"),
                string: "public class Qux<T, U> { private let x = 1 }"
            )
            await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                #expect(error.stdout.contains("2 breaking changes detected in Qux"))
                #expect(error.stdout.contains("💔 API breakage: class Qux has generic signature change from <T> to <T, U>"))
                #expect(error.stdout.contains("💔 API breakage: var Qux.x has been removed"))
                #expect(error.stdout.contains("1 breaking change detected in Baz"))
                #expect(error.stdout.contains("💔 API breakage: func bar() has been removed"))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8926", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testBreakageAllowlist(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Baz", "Baz.swift"),
                string: #"public func baz() -> String { "hello, world!" }"#
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Qux", "Qux.swift"),
                string: "public class Qux<T, U> { private let x = 1 }"
            )
            let customAllowlistPath = packageRoot.appending(components: "foo", "allowlist.txt")
            try localFileSystem.writeFileContents(
                customAllowlistPath,
                string: "API breakage: class Qux has generic signature change from <T> to <T, U>\n"
            )
            await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3", "--breakage-allowlist-path", customAllowlistPath.pathString],
                            packagePath: packageRoot, buildSystem: buildSystem)
            ) { error in
                #expect(!error.stdout.contains("💔 API breakage: class Qux has generic signature change from <T> to <T, U>"))
                #expect(error.stdout.contains("1 breaking change detected in Qux"))
                #expect(error.stdout.contains("💔 API breakage: var Qux.x has been removed"))
                #expect(error.stdout.contains("1 breaking change detected in Baz"))
                #expect(error.stdout.contains("💔 API breakage: func bar() has been removed"))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8926", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testCheckVendedModulesOnly(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("NonAPILibraryTargets")
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Foo", "Foo.swift"),
                string: #"public func baz() -> String { "hello, world!" }"#
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Bar", "Bar.swift"),
                string: "public class Qux<T, U> { private let x = 1 }"
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Baz", "Baz.swift"),
                string: "public enum Baz {case a, b, c }"
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Qux", "Qux.swift"),
                string: "public class Qux<T, U> { private let x = 1 }"
            )
            try await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                #expect(error.stdout.contains("💔 API breakage"))
                let regex = try Regex("\\d+ breaking change(s?) detected in Foo")
                #expect(error.stdout.contains(regex))
                #expect(error.stdout.contains(regex))
                #expect(error.stdout.contains(regex))
                // Qux is not part of a library product, so any API changes should be ignored
                #expect(!error.stdout.contains("Qux"))
            }
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .requiresAPIDigester,
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8926", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testFilters(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("NonAPILibraryTargets")
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Foo", "Foo.swift"),
                string: #"public func baz() -> String { "hello, world!" }"#
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Bar", "Bar.swift"),
                string: "public class Qux<T, U> { private let x = 1 }"
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Baz", "Baz.swift"),
                string: "public enum Baz {case a, b, c }"
            )
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Qux", "Qux.swift"),
                string: "public class Qux<T, U> { private let x = 1 }"
            )
            try await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3", "--products", "One", "--targets", "Bar"], packagePath: packageRoot, buildSystem: buildSystem)
            ) { error in
                #expect(error.stdout.contains("💔 API breakage"))
                let regex = try Regex("\\d+ breaking change(s?) detected in Foo")

                #expect(error.stdout.contains(regex))

                // Baz and Qux are not included in the filter, so any API changes should be ignored.
                #expect(!error.stdout.contains("Baz"))
                #expect(!error.stdout.contains("Qux"))
            }

            // Diff a target which didn't have a baseline generated as part of the first invocation
            try await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3", "--targets", "Baz"], packagePath: packageRoot, buildSystem: buildSystem)
            ) { error in
                #expect(error.stdout.contains("💔 API breakage"))
                let regex = try Regex("\\d+ breaking change(s?) detected in Baz")
                #expect(error.stdout.contains(regex))
                // Only Baz is included, we should not see any other API changes.
                #expect(!error.stdout.contains("Foo"))
                #expect(!error.stdout.contains("Bar"))
                #expect(!error.stdout.contains("Qux"))
            }

            // Test diagnostics
            await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3", "--targets", "NotATarget", "Exec", "--products", "NotAProduct", "Exec"],
                            packagePath: packageRoot, buildSystem: buildSystem)
            ) { error in
                #expect(error.stderr.contains("error: no such product 'NotAProduct'"))
                #expect(error.stderr.contains("error: no such target 'NotATarget'"))
                #expect(error.stderr.contains("'Exec' is not a library product"))
                #expect(error.stderr.contains("'Exec' is not a library target"))
            }
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/9699", relationship: .defect),
        .requiresAPIDigester,
        arguments: SupportedBuildSystemOnAllPlatforms
    )
    func testAPIDiffOfModuleWithCDependency(buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue {
            try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
                let packageRoot = fixturePath.appending("CTargetDep")
                // Overwrite the existing decl.
                try localFileSystem.writeFileContents(packageRoot.appending(components: "Sources", "Bar", "Bar.swift"), string:
                    """
                    import Foo

                    public func bar() -> String {
                        foo()
                        return "hello, world!"
                    }
                    """
                )
                await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                    #expect(error.stdout.contains("1 breaking change detected in Bar"), "stderr: \(error.stderr)")
                    #expect(error.stdout.contains("💔 API breakage: func bar() has return type change from Swift.Int to Swift.String"), "stderr: \(error.stderr)")
                }

                // Report an error if we explicitly ask to diff a C-family target
                await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "1.2.3", "--targets", "Foo"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                    #expect(error.stderr.contains("error: 'Foo' is not a Swift language target"), "stdout: \(error.stdout)")
                }
            }
        } when: {
            #if compiler(>=6.3)
            false
            #else
            buildSystem == .swiftbuild && [.macOS, .linux].contains(ProcessInfo.hostOperatingSystem) // <unknown>:0: error: missing required module 'Foo'
            #endif
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .requiresAPIDigester,
        .issue("https://github.com/swiftlang/swift-package-manager/issues/9699", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms
    )
    func testAPIDiffOfVendoredCDependency(buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue {
            try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
                let packageRoot = fixturePath.appending("CIncludePath")
                let (output, _) = try await execute(["diagnose-api-breaking-changes", "main"], packagePath: packageRoot, buildSystem: buildSystem)

                #expect(output.contains("No breaking changes detected in Sample"))
            }
        } when: {
            #if compiler(>=6.3)
            false
            #else
            buildSystem == .swiftbuild && [.macOS, .linux].contains(ProcessInfo.hostOperatingSystem) // <unknown>:0: error: missing required module 'Foo'
            #endif
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .requiresAPIDigester,
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8926", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testNoBreakingChanges(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            // Introduce an API-compatible change
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Baz", "Baz.swift"),
                string: "public func bar() -> Int { 100 }"
            )
            let (output, _) = try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)
            #expect(output.contains("No breaking changes detected in Baz"))
            #expect(output.contains("No breaking changes detected in Qux"))
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .requiresAPIDigester,
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8926", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testAPIDiffAfterAddingNewTarget(buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue(isIntermittent: true) {
            try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
                let packageRoot = fixturePath.appending("Bar")
                try localFileSystem.createDirectory(packageRoot.appending(components: "Sources", "Foo"))
                try localFileSystem.writeFileContents(
                    packageRoot.appending(components: "Sources", "Foo", "Foo.swift"),
                    string: #"public let foo = "All new module!""#
                )
                try localFileSystem.writeFileContents(packageRoot.appending("Package.swift"), string:
                    """
                    // swift-tools-version:4.2
                    import PackageDescription

                    let package = Package(
                        name: "Bar",
                        products: [
                            .library(name: "Baz", targets: ["Baz"]),
                            .library(name: "Qux", targets: ["Qux", "Foo"]),
                        ],
                        targets: [
                            .target(name: "Baz"),
                            .target(name: "Qux"),
                            .target(name: "Foo")
                        ]
                    )
                    """
                )
                let (output, _) = try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)
                #expect(output.contains("No breaking changes detected in Baz"))
                #expect(output.contains("No breaking changes detected in Qux"))
                #expect(output.contains("Skipping Foo because it does not exist in the baseline"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.isHostAmazonLinux2()
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/10748", relationship: .verifies),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testAPIDiffAfterRemovingTargetFromProduct(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/ProductTargetRemoved") { packageRoot in
            // This fixture's `Package.swift` lives directly in the fixture directory,
            // so `fixture(createGitRepo:)` doesn't auto-tag it; tag it ourselves.
            initGitRepo(packageRoot, tag: "1.2.3", addFile: false)
            // Remove `Bar` from the product's target list while keeping the `Bar`
            // target (and its sources) in the package, mirroring GH #10748.
            try localFileSystem.writeFileContents(packageRoot.appending("Package.swift"), string:
                """
                // swift-tools-version:4.2
                import PackageDescription

                let package = Package(
                    name: "ProductTargetRemoved",
                    products: [
                        .library(name: "ProductTargetRemoved", targets: ["Foo"]),
                    ],
                    targets: [
                        .target(name: "Foo"),
                        .target(name: "Bar"),
                    ]
                )
                """
            )
            let (output, _) = try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)
            #expect(output.contains("No breaking changes detected in Foo"))
            #expect(!output.contains("Bar"))
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/10750", relationship: .verifies),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testFailOnRemovedTarget(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/ProductTargetRemoved") { packageRoot in
            initGitRepo(packageRoot, tag: "1.2.3", addFile: false)
            let command = ["diagnose-api-breaking-changes", "1.2.3", "--fail-on-removed-target"]

            // Nothing was removed yet.
            let (unchangedOutput, _) = try await execute(command, packagePath: packageRoot, buildSystem: buildSystem)
            #expect(unchangedOutput.contains("No breaking changes detected in Foo"))
            #expect(unchangedOutput.contains("No breaking changes detected in Bar"))

            // Replace `Bar` with a new target in the product.
            try localFileSystem.writeFileContents(
                packageRoot.appending(components: "Sources", "Baz", "Baz.swift"),
                string: "public func baz() {}"
            )
            try localFileSystem.writeFileContents(packageRoot.appending("Package.swift"), string:
                """
                // swift-tools-version:4.2
                import PackageDescription

                let package = Package(
                    name: "ProductTargetRemoved",
                    products: [
                        .library(name: "ProductTargetRemoved", targets: ["Foo", "Baz"]),
                    ],
                    targets: [
                        .target(name: "Foo"),
                        .target(name: "Bar"),
                        .target(name: "Baz"),
                    ]
                )
                """
            )

            for filter in [[], ["--products", "ProductTargetRemoved"]] {
                await expectThrowsCommandExecutionError(
                    try await execute(command + filter, packagePath: packageRoot, buildSystem: buildSystem)
                ) { error in
                    #expect(error.stdout.contains("No breaking changes detected in Foo"))
                    #expect(error.stdout.contains("1 breaking change detected in Bar"))
                    #expect(error.stdout.contains("💔 API breakage: Bar has been removed"))
                    // A new target isn't a breaking change.
                    #expect(error.stdout.contains("Skipping Baz because it does not exist in the baseline"))
                }
            }

            // `Bar` isn't part of this comparison.
            let (filteredOutput, _) = try await execute(command + ["--targets", "Foo"], packagePath: packageRoot, buildSystem: buildSystem)
            #expect(!filteredOutput.contains("Bar"))

            let allowlistPath = packageRoot.appending("allowlist.txt")
            try localFileSystem.writeFileContents(allowlistPath, string: "API breakage: Bar has been removed\n")
            let (allowedOutput, _) = try await execute(
                command + ["--breakage-allowlist-path", allowlistPath.pathString],
                packagePath: packageRoot,
                buildSystem: buildSystem
            )
            #expect(allowedOutput.contains("No breaking changes detected in Foo"))
            #expect(!allowedOutput.contains("Bar"))
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testAPIDiffPackageWithPlugin(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("WithPlugin")
            let (output, _) = try await execute(["diagnose-api-breaking-changes", "1.2.3"], packagePath: packageRoot, buildSystem: buildSystem)
            #expect(output.contains("No breaking changes detected in TargetLib"))
        }
    }

    @Test(
        .issue("https://github.com/swiftlang/swift-package-manager/issues/10594", relationship: .verifies),
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testAPIDiffPackageWithBuildToolPluginBackedByExecutable(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/WithBuildToolPlugin") { fixturePath in
            initGitRepo(fixturePath, tag: "1.2.3", addFile: false)
            let (output, _) = try await execute(
                ["diagnose-api-breaking-changes", "1.2.3"],
                packagePath: fixturePath,
                buildSystem: buildSystem,
            )
            #expect(output.contains("No breaking changes detected in Lib"))
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testBadTreeish(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Foo")
            await expectThrowsCommandExecutionError(try await execute(["diagnose-api-breaking-changes", "7.8.9"], packagePath: packageRoot, buildSystem: buildSystem)) { error in
                #expect(error.stderr.contains("error: Couldn’t get revision"))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testBranchUpdate(buildSystem: BuildSystemProvider.Kind) async throws {
        try await withTemporaryDirectory { baselineDir in
            try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
                let packageRoot = fixturePath.appending("Foo")
                let repo = GitRepository(path: packageRoot)
                try repo.checkout(newBranch: "feature")
                // Overwrite the existing decl.
                try localFileSystem.writeFileContents(
                    packageRoot.appending("Foo.swift"),
                    string: "public let foo = 42"
                )
                try repo.stage(file: "Foo.swift")
                try repo.commit(message: "Add foo")
                await expectThrowsCommandExecutionError(
                    try await execute(["diagnose-api-breaking-changes", "main", "--baseline-dir", baselineDir.pathString],
                                      packagePath: packageRoot,
                                      buildSystem: buildSystem)
                ) { error in
                    #expect(error.stdout.contains("1 breaking change detected in Foo"))
                    #expect(error.stdout.contains("💔 API breakage: func foo() has been removed"))
                }

                // Update `main` and ensure the baseline is regenerated.
                try repo.checkout(revision: .init(identifier: "main"))
                try localFileSystem.writeFileContents(
                    packageRoot.appending("Foo.swift"),
                    string: "public let foo = 42"
                )
                try repo.stage(file: "Foo.swift")
                try repo.commit(message: "Add foo")
                try repo.checkout(revision: .init(identifier: "feature"))
                let (output, _) = try await execute(["diagnose-api-breaking-changes", "main", "--baseline-dir", baselineDir.pathString],
                                                    packagePath: packageRoot,
                                                    buildSystem: buildSystem)
                #expect(output.contains("No breaking changes detected in Foo"))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testBaselineDirOverride(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Foo")
            // Overwrite the existing decl.
            try localFileSystem.writeFileContents(
                packageRoot.appending("Foo.swift"),
                string: "public let foo = 42"
            )

            let baselineDir = fixturePath.appending("Baselines")
            let repo = GitRepository(path: packageRoot)
            let revision = try repo.resolveRevision(identifier: "1.2.3")

            await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3", "--baseline-dir", baselineDir.pathString], packagePath: packageRoot, buildSystem: buildSystem)
            ) { error in
                #expect(error.stdout.contains("1 breaking change detected in Foo"))
                #expect(error.stdout.contains("💔 API breakage: func foo() has been removed"))
                let baseName: String
                if buildSystem == .swiftbuild {
                    baseName = "Foo"
                } else {
                    baseName = "Foo.json"
                }
                #expect(localFileSystem.exists(baselineDir.appending(components: revision.identifier, baseName)))
            }
        }
    }

    @Test(
        .requiresAPIDigester,
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testRegenerateBaseline(buildSystem: BuildSystemProvider.Kind) async throws {
        try await fixture(name: "Miscellaneous/APIDiff/", createGitRepo: true) { fixturePath in
            let packageRoot = fixturePath.appending("Foo")
            // Overwrite the existing decl.
            try localFileSystem.writeFileContents(
                packageRoot.appending("Foo.swift"),
                string: "public let foo = 42"
            )

            let repo = GitRepository(path: packageRoot)
            let revision = try repo.resolveRevision(identifier: "1.2.3")

            let baselineDir = fixturePath.appending("Baselines")
            let fooBaselinePath: AbsolutePath
            if buildSystem == .swiftbuild {
                fooBaselinePath = baselineDir.appending(components: revision.identifier, "Foo")
            } else {
                fooBaselinePath = baselineDir.appending(components: revision.identifier, "Foo.json")
            }

            var initialTimestamp: Date?
            try await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3",
                             "--baseline-dir", baselineDir.pathString],
                            packagePath: packageRoot,
                                 buildSystem: buildSystem)
            ) { error in
                #expect(error.stdout.contains("1 breaking change detected in Foo"))
                #expect(error.stdout.contains("💔 API breakage: func foo() has been removed"))
                #expect(localFileSystem.exists(fooBaselinePath))
                initialTimestamp = try localFileSystem.getFileInfo(fooBaselinePath).modTime
            }

            // Accomodate filesystems with low resolution timestamps
            try await Task.sleep(for: .seconds(1))

            try await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3",
                             "--baseline-dir", baselineDir.pathString],
                            packagePath: packageRoot,
                                 buildSystem: buildSystem)
            ) { error in
                #expect(error.stdout.contains("1 breaking change detected in Foo"))
                #expect(error.stdout.contains("💔 API breakage: func foo() has been removed"))
                let newTimestamp = try localFileSystem.getFileInfo(fooBaselinePath).modTime
                #expect(newTimestamp == initialTimestamp)
            }

            // Accomodate filesystems with low resolution timestamps
            try await Task.sleep(for: .seconds(1))

            await expectThrowsCommandExecutionError(
                try await execute(["diagnose-api-breaking-changes", "1.2.3",
                             "--baseline-dir", baselineDir.pathString, "--regenerate-baseline"],
                            packagePath: packageRoot,
                                 buildSystem: buildSystem)
            ) { error in
                #expect(error.stdout.contains("1 breaking change detected in Foo"))
                #expect(error.stdout.contains("💔 API breakage: func foo() has been removed"))
                #expect((try? localFileSystem.getFileInfo(fooBaselinePath).modTime) != initialTimestamp)
            }
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.ExperimentalApiDiff,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testOldName(buildSystem: BuildSystemProvider.Kind) async throws {
        await expectThrowsCommandExecutionError(try await execute(["experimental-api-diff", "1.2.3", "--regenerate-baseline"], packagePath: nil, buildSystem: buildSystem)) { error in
            #expect(error.stdout.contains("`swift package experimental-api-diff` has been renamed to `swift package diagnose-api-breaking-changes`"))
        }
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
    )
    func serializedDiagnosticLocationWithFilePath() throws {
        let file = AbsolutePath.root.appending(components: "src", "Foo.swift")
        let metadata = try #require(
            ObservabilityMetadata.serializedDiagnosticLocation(filename: file.pathString, line: 12)
        )
        #expect(metadata.fileLocation == FileLocation(file, line: 12))
    }

    @Test(
        .tags(
            .Feature.Command.Package.DiagnoseApiBreakingChanges,
        ),
        .bug("https://github.com/swiftlang/swift-package-manager/issues/10868"),
        arguments: ["Swift.AnyHashable", "<compiler-generated>", ""],
    )
    func serializedDiagnosticLocationWithoutFilePath(filename: String) {
        #expect(ObservabilityMetadata.serializedDiagnosticLocation(filename: filename, line: 2) == nil)
    }
}
