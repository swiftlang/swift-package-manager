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
import PackageLoading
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

    #if os(Windows)
    func testManifestAtDriveRoot() async throws {
        // A package at the root of a Windows drive, such as `X:\`, has the identity `x:`.
        let identity = PackageIdentity(path: try AbsolutePath(validating: #"X:\"#))
        XCTAssertEqual(identity.description, "x:")

        try await testWithTemporaryDirectory { tmpdir in
            let packageDir = tmpdir.appending("pkg")
            let cacheDir = tmpdir.appending("cache")
            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                serializedDiagnostics: true,
                cacheDir: cacheDir
            )

            let manifestPath = packageDir.appending(component: Manifest.filename)
            try localFileSystem.createDirectory(packageDir)
            try localFileSystem.writeFileContents(
                manifestPath,
                string: """
                import PackageDescription
                let package = Package(name: "Trivial")
                """
            )

            let observability = ObservabilitySystem.makeForTesting()
            let identityResolver = DefaultIdentityResolver()
            let manifest = try await manifestLoader.load(
                manifestPath: manifestPath,
                manifestToolsVersion: self.toolsVersion,
                packageIdentity: identity,
                packageKind: .root(packageDir),
                packageLocation: packageDir.pathString,
                packageVersion: nil,
                identityResolver: identityResolver,
                dependencyMapper: DefaultDependencyMapper(identityResolver: identityResolver),
                fileSystem: localFileSystem,
                observabilityScope: observability.topScope,
                delegateQueue: .sharedConcurrent
            )

            XCTAssertNoDiagnostics(observability.diagnostics)
            XCTAssertEqual(manifest.displayName, "Trivial")
            // Nothing from compiling the manifest should be written next to it.
            XCTAssertEqual(try localFileSystem.getDirectoryContents(packageDir), [Manifest.filename])
            // The serialized diagnostics should end up in the cache directory.
            XCTAssertEqual(
                try localFileSystem.getDirectoryContents(cacheDir.appending("ManifestLoading")),
                ["x_.dia"]
            )
        }
    }
    #endif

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
