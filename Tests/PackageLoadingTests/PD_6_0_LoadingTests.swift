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
import PackageModel
import SourceControl
import _InternalTestSupport
import XCTest
import Testing

final class PackageDescription6_0LoadingTests: PackageDescriptionLoadingTests {
    override var toolsVersion: ToolsVersion {
        .v6_0
    }

    func testPackageContextGitStatus() async throws {
        let content = """
                import PackageDescription
                let package = Package(name: "\\(Context.gitInformation?.hasUncommittedChanges == true)")
                """

        try await loadRootManifestWithBasicGitRepository(manifestContent: content) { manifest, observability in
            XCTAssertNoDiagnostics(observability.diagnostics)
            XCTAssertEqual(manifest.displayName, "true")
        }
    }

    func testPackageContextGitTag() async throws {
        let content = """
                import PackageDescription
                let package = Package(name: "\\(Context.gitInformation?.currentTag ?? "")")
                """

        try await loadRootManifestWithBasicGitRepository(manifestContent: content) { manifest, observability in
            XCTAssertNoDiagnostics(observability.diagnostics)
            XCTAssertEqual(manifest.displayName, "lunch")
        }
    }

    func testPackageContextGitCommit() async throws {
        let content = """
                import PackageDescription
                let package = Package(name: "\\(Context.gitInformation?.currentCommit ?? "")")
                """

        try await loadRootManifestWithBasicGitRepository(manifestContent: content) { manifest, observability in
            XCTAssertNoDiagnostics(observability.diagnostics)

            let repo = GitRepository(path: manifest.path.parentDirectory)
            let currentRevision = try await repo.getCurrentRevision()
            XCTAssertEqual(manifest.displayName, currentRevision.identifier)
        }
    }

    func testSwiftLanguageModesPerTarget() async throws {
        let content = """
                import PackageDescription
                let package = Package(
                    name: "Foo",
                    defaultLocalization: "fr",
                    products: [],
                    targets: [
                        .target(
                            name: "Foo",
                            swiftSettings: [
                                .swiftLanguageMode(.v5)
                            ]
                        ),
                        .target(
                            name: "Bar",
                            swiftSettings: [
                                .swiftLanguageVersion(.v6)
                            ]
                        )
                    ]
                )
                """

        let observability = ObservabilitySystem.makeForTesting()
        let (_, validationDiagnostics) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
        XCTAssertNoDiagnostics(validationDiagnostics)
        testDiagnostics(observability.diagnostics) { result in
            result.checkUnordered(diagnostic: .contains("'swiftLanguageVersion' is deprecated: renamed to 'swiftLanguageMode(_:_:)'"), severity: .warning)
        }
    }

    private static let llbuildManifest = """
            import PackageDescription
            let package = Package(
                name: "Example",
                dependencies: [
                    .package(url: "https://github.com/swiftlang/swift-llbuild.git", from: "1.0.0"),
                ],
                targets: [
                    .target(name: "Example", dependencies: [
                        .product(name: "llbuildSwift", package: "swift-llbuild"),
                    ]),
                ]
            )
            """

    func testProductPackageFollowsMirrorOfDeclaredDependency() async throws {
        let identityResolver = DefaultIdentityResolver(
            locationMapper: { $0 == "https://github.com/swiftlang/swift-llbuild.git" ? "https://mirror.com/llbuild.git" : $0 }
        )

        let dependencies = try await loadLlbuildManifestTargetDependencies(identityResolver: identityResolver)
        XCTAssertEqual(dependencies, [.product(name: "llbuildSwift", package: "llbuild")])
    }

    func testProductPackageIgnoresMirrorOfUndeclaredDependency() async throws {
        // `apple/swift-llbuild` shares the `swift-llbuild` identity but isn't declared.
        let identityResolver = DefaultIdentityResolver(
            locationMapper: { $0 == "https://github.com/apple/swift-llbuild.git" ? "https://mirror.com/llbuild.git" : $0 }
        )

        let dependencies = try await loadLlbuildManifestTargetDependencies(identityResolver: identityResolver)
        XCTAssertEqual(dependencies, [.product(name: "llbuildSwift", package: "swift-llbuild")])
    }

    func testProductPackageFollowsRegistryMirrorOfDeclaredDependency() async throws {
        let identityResolver = DefaultIdentityResolver(
            locationMapper: { $0 == "https://github.com/swiftlang/swift-llbuild.git" ? "swiftlang.llbuild" : $0 }
        )

        let dependencies = try await loadLlbuildManifestTargetDependencies(identityResolver: identityResolver)
        XCTAssertEqual(dependencies, [.product(name: "llbuildSwift", package: "swiftlang.llbuild")])
    }

    private func loadLlbuildManifestTargetDependencies(
        identityResolver: IdentityResolver,
        file: StaticString = #file,
        line: UInt = #line
    ) async throws -> [TargetDescription.Dependency]? {
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, validationDiagnostics) = try await loadAndValidateManifest(
            Self.llbuildManifest,
            identityResolver: identityResolver,
            observabilityScope: observability.topScope,
            file: file,
            line: line
        )
        XCTAssertNoDiagnostics(validationDiagnostics, file: file, line: line)
        XCTAssertNoDiagnostics(observability.diagnostics, file: file, line: line)
        return manifest.targets.first?.dependencies
    }

    private func loadRootManifestWithBasicGitRepository(
        manifestContent: String,
        validator: (Manifest, TestingObservability) async throws -> ()
    ) async throws {
        let observability = ObservabilitySystem.makeForTesting()

        try await testWithTemporaryDirectory { tmpdir in
            let manifestPath = tmpdir.appending(component: Manifest.filename)
            try localFileSystem.writeFileContents(manifestPath, string: manifestContent)
            try localFileSystem.writeFileContents(tmpdir.appending("best.txt"), string: "best")

            let repo = GitRepository(path: tmpdir)
            try repo.create()
            try repo.stage(file: manifestPath.pathString)
            try repo.commit(message: "best")
            try repo.tag(name: "lunch")

            let manifest = try await manifestLoader.load(
                manifestPath: manifestPath,
                packageKind: .root(tmpdir),
                toolsVersion: self.toolsVersion,
                fileSystem: localFileSystem,
                observabilityScope: observability.topScope
            )

            try await validator(manifest, observability)
        }
    }
}
