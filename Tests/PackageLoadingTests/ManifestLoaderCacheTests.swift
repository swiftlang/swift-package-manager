//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2020-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@testable import Basics
@testable import PackageLoading
import PackageModel
import SourceControl
import _InternalTestSupport
import XCTest
import Testing

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
final class ManifestLoaderCacheTests: XCTestCase {

    func testDBCaching() async throws {
        try await testWithTemporaryDirectory { path in
            let fileSystem = localFileSystem
            let observability = ObservabilitySystem.makeForTesting()

            let manifestPath = path.appending(components: "pkg", "Package.swift")
            try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription
                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: []),
                        ]
                    )
                    """
            )

            let delegate = ManifestTestDelegate()

            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                useInMemoryCache: false,
                cacheDir: path,
                delegate: delegate
            )

            func check(loader: ManifestLoader, expectCached: Bool) async throws {
                delegate.clear()

                let manifest = try await XCTAsyncUnwrap(try await loader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(manifestPath.parentDirectory),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                ))

                XCTAssertNoDiagnostics(observability.diagnostics)
                await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                XCTAssertEqual(manifest.displayName, "Trivial")
                XCTAssertEqual(manifest.targets[0].name, "foo")
            }

            try await check(loader: manifestLoader, expectCached: false)
            for _ in 0..<2 {
                try await check(loader: manifestLoader, expectCached: true)
            }

            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription

                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: [  ]),
                        ]
                    )

                    """
            )

            try await check(loader: manifestLoader, expectCached: false)
            for _ in 0..<2 {
                try await check(loader: manifestLoader, expectCached: true)
            }

            let noCacheLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                useInMemoryCache: false,
                cacheDir: .none,
                delegate: delegate
            )
            for _ in 0..<2 {
                try await check(loader: noCacheLoader, expectCached: false)
            }

            // Resetting the cache should allow us to remove the cache
            // directory without triggering assertions in sqlite.
            await manifestLoader.purgeCache(observabilityScope: observability.topScope)
            XCTAssertNoDiagnostics(observability.diagnostics)
            try fileSystem.removeFileTree(path)
        }
    }

    func testInMemoryCaching() async throws {
        let fileSystem = InMemoryFileSystem()
        let observability = ObservabilitySystem.makeForTesting()

        let manifestPath = AbsolutePath.root.appending(components: "pkg", "Package.swift")
        try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
        try fileSystem.writeFileContents(
            manifestPath,
            string: """
                import PackageDescription
                let package = Package(
                    name: "Trivial",
                    targets: [
                        .target(
                            name: "foo",
                            dependencies: []),
                    ]
                )
                """
        )

        let delegate = ManifestTestDelegate()

        let manifestLoader = ManifestLoader(
            toolchain: try UserToolchain.default,
            useInMemoryCache: true,
            cacheDir: .none,
            delegate: delegate
        )

        func check(loader: ManifestLoader, expectCached: Bool) async throws {
            delegate.clear()

            let manifest = try await XCTAsyncUnwrap(try await loader.load(
                manifestPath: manifestPath,
                packageKind: .root(manifestPath.parentDirectory),
                toolsVersion: .current,
                fileSystem: fileSystem,
                observabilityScope: observability.topScope
            ))

            XCTAssertNoDiagnostics(observability.diagnostics)
            await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
            await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
            XCTAssertEqual(manifest.displayName, "Trivial")
            XCTAssertEqual(manifest.targets[0].name, "foo")
        }

        try await check(loader: manifestLoader, expectCached: false)
        for _ in 0..<2 {
            try await check(loader: manifestLoader, expectCached: true)
        }

        try fileSystem.writeFileContents(
            manifestPath,
            string: """
                import PackageDescription

                let package = Package(
                    name: "Trivial",
                    targets: [
                        .target(
                            name: "foo",
                            dependencies: [  ]),
                    ]
                )

                """
        )

        try await check(loader: manifestLoader, expectCached: false)
        for _ in 0..<2 {
            try await check(loader: manifestLoader, expectCached: true)
        }

        let noCacheLoader = ManifestLoader(
            toolchain: try UserToolchain.default,
            useInMemoryCache: false,
            cacheDir: .none,
            delegate: delegate
        )
        for _ in 0..<2 {
            try await check(loader: noCacheLoader, expectCached: false)
        }

        await manifestLoader.purgeCache(observabilityScope: observability.topScope)
        XCTAssertNoDiagnostics(observability.diagnostics)
    }

    func testContentBasedCaching() async throws {
        try await testWithTemporaryDirectory { path in
            let manifest = """
                import PackageDescription
                let package = Package(
                    name: "Trivial",
                    targets: [
                        .target(name: "foo"),
                    ]
                )
            """

            let delegate = ManifestTestDelegate()

            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                cacheDir: path,
                delegate: delegate
            )

            func check(loader: ManifestLoader, manifest: String) async throws {
                let fileSystem = InMemoryFileSystem()
                let observability = ObservabilitySystem.makeForTesting()

                let manifestPath = AbsolutePath.root.appending(component: Manifest.filename)
                try fileSystem.writeFileContents(manifestPath, string: manifest)

                let m = try await manifestLoader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(.root),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                )

                XCTAssertNoDiagnostics(observability.diagnostics)
                XCTAssertEqual(m.displayName, "Trivial")
            }

            do {
                try await check(loader: manifestLoader, manifest: manifest)
                await XCTAssertAsyncEqual(await delegate.loaded().count, 1)
                await XCTAssertAsyncEqual(await delegate.parsed().count, 1)
            }

            do {
                try await check(loader: manifestLoader, manifest: manifest)
                await XCTAssertAsyncEqual(await delegate.loaded().count, 2)
                await XCTAssertAsyncEqual(await delegate.parsed().count, 1)
            }

            do {
                try await check(loader: manifestLoader, manifest: manifest + "\n\n")
                await XCTAssertAsyncEqual(await delegate.loaded().count, 3)
                await XCTAssertAsyncEqual(await delegate.parsed().count, 2)
            }
        }
    }

    func testCacheInvalidateOnBuildToolsFlags() async throws {
        try await testWithTemporaryDirectory { path in
            let fileSystem = InMemoryFileSystem()
            let observability = ObservabilitySystem.makeForTesting()

            let manifestPath = path.appending(components: "pkg", "Package.swift")
            try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription
                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: []),
                        ]
                    )
                    #if TEST_BUILD_FLAG
                    package.targets[0].name = "bar"
                    #endif
                    """
            )

            try await check(expectCached: false, extraManifestFlags: [], targetName: "foo")
            try await check(expectCached: true, extraManifestFlags: [], targetName: "foo")
            // Cache key should take into account the extra flags.
            try await check(expectCached: false, extraManifestFlags: ["-DTEST_BUILD_FLAG"], targetName: "bar")
            try await check(expectCached: true, extraManifestFlags: ["-DTEST_BUILD_FLAG"], targetName: "bar")
            // Cache should hit after back to original flags.
            try await check(expectCached: true, extraManifestFlags: [], targetName: "foo")

            func check(expectCached: Bool, extraManifestFlags: [String], targetName: String) async throws {
                let delegate = ManifestTestDelegate()

                let loader = ManifestLoader(
                    toolchain: try UserToolchain.default,
                    cacheDir: path,
                    extraManifestFlags: extraManifestFlags,
                    delegate: delegate
                )

                let manifest = try await XCTAsyncUnwrap(try await loader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(manifestPath.parentDirectory),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                ))

                XCTAssertNoDiagnostics(observability.diagnostics)
                await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                XCTAssertEqual(manifest.displayName, "Trivial")
                XCTAssertEqual(manifest.targets[0].name, targetName)
            }
        }
    }

    func testCacheInvalidationOnEnv() async throws {
        try await testWithTemporaryDirectory { path in
            let fileSystem = InMemoryFileSystem()
            let observability = ObservabilitySystem.makeForTesting()

            let manifestPath = path.appending(components: "pkg", "Package.swift")
            try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription
                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: []),
                        ]
                    )
                    """
            )

            let delegate = ManifestTestDelegate()

            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                cacheDir: path,
                delegate: delegate
            )

            try await check(loader: manifestLoader, expectCached: false)
            try await check(loader: manifestLoader, expectCached: true)

            try await Environment.makeCustom(["SWIFTPM_MANIFEST_CACHE_TEST": "1"]) {
                try await check(loader: manifestLoader, expectCached: false)
                try await check(loader: manifestLoader, expectCached: true)
            }

            try await Environment.makeCustom(["SWIFTPM_MANIFEST_CACHE_TEST": "2"]) {
                try await check(loader: manifestLoader, expectCached: false)
                try await check(loader: manifestLoader, expectCached: true)
            }

            try await check(loader: manifestLoader, expectCached: true)

            func check(loader: ManifestLoader, expectCached: Bool) async throws {
                delegate.clear()

                let manifest = try await XCTAsyncUnwrap(try await loader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(manifestPath.parentDirectory),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                ))

                XCTAssertNoDiagnostics(observability.diagnostics)
                await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                XCTAssertEqual(manifest.displayName, "Trivial")
                XCTAssertEqual(manifest.targets[0].name, "foo")
            }
        }
    }

    func testCacheNotInvalidatedByEnvManifestCannotRead() async throws {
        try await testWithTemporaryDirectory { path in
            let fileSystem = InMemoryFileSystem()
            let observability = ObservabilitySystem.makeForTesting()

            let manifestPath = path.appending(components: "pkg", "Package.swift")
            try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription
                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: []),
                        ]
                    )
                    """
            )

            let delegate = ManifestTestDelegate()

            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                useInMemoryCache: false,
                cacheDir: path,
                delegate: delegate
            )

            try await check(loader: manifestLoader, expectCached: false)
            try await check(loader: manifestLoader, expectCached: true)

            try await Environment.makeCustom(["MANIFEST_CACHE_TEST": "1"]) {
                try await check(loader: manifestLoader, expectCached: true)
            }

            try await Environment.makeCustom(["MANIFEST_CACHE_TEST": "2"]) {
                try await check(loader: manifestLoader, expectCached: true)
            }

            func check(loader: ManifestLoader, expectCached: Bool) async throws {
                delegate.clear()

                let manifest = try await XCTAsyncUnwrap(try await loader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(manifestPath.parentDirectory),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                ))

                XCTAssertNoDiagnostics(observability.diagnostics)
                await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                XCTAssertEqual(manifest.displayName, "Trivial")
                XCTAssertEqual(manifest.targets[0].name, "foo")
            }
        }
    }

    func testCacheInvalidationOnEnvManifestReads() async throws {
        let manifests = [
            """
            import PackageDescription
            let package = Package(
                name: "Trivial",
                targets: [
                    .target(
                        name: Context.environment["MANIFEST_CACHE_TEST"] ?? "foo",
                        dependencies: []),
                ]
            )
            """,
            """
            import Foundation
            import PackageDescription
            let package = Package(
                name: "Trivial",
                targets: [
                    .target(
                        name: ProcessInfo.processInfo.environment["MANIFEST_CACHE_TEST"] ?? "foo",
                        dependencies: []),
                ]
            )
            """,
        ]

        for contents in manifests {
            try await testWithTemporaryDirectory { path in
                let fileSystem = InMemoryFileSystem()
                let observability = ObservabilitySystem.makeForTesting()

                let manifestPath = path.appending(components: "pkg", "Package.swift")
                try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
                try fileSystem.writeFileContents(manifestPath, string: contents)

                let delegate = ManifestTestDelegate()

                let manifestLoader = ManifestLoader(
                    toolchain: try UserToolchain.default,
                    useInMemoryCache: false,
                    cacheDir: path,
                    delegate: delegate
                )

                try await check(loader: manifestLoader, expectCached: false, targetName: "foo")
                try await check(loader: manifestLoader, expectCached: true, targetName: "foo")

                try await Environment.makeCustom(["MANIFEST_CACHE_TEST": "bar"]) {
                    try await check(loader: manifestLoader, expectCached: false, targetName: "bar")
                    try await check(loader: manifestLoader, expectCached: true, targetName: "bar")
                }

                try await check(loader: manifestLoader, expectCached: true, targetName: "foo")

                func check(loader: ManifestLoader, expectCached: Bool, targetName: String) async throws {
                    delegate.clear()

                    let manifest = try await XCTAsyncUnwrap(try await loader.load(
                        manifestPath: manifestPath,
                        packageKind: .root(manifestPath.parentDirectory),
                        toolsVersion: .current,
                        fileSystem: fileSystem,
                        observabilityScope: observability.topScope
                    ))

                    XCTAssertNoDiagnostics(observability.diagnostics)
                    await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                    await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                    XCTAssertEqual(manifest.targets[0].name, targetName)
                }
            }
        }
    }

    func testCanReadEnvironment() {
        func canReadEnvironment(_ manifest: String) -> Bool {
            ManifestLoader.CacheKey.canReadEnvironment(manifestContents: Array(manifest.utf8))
        }

        XCTAssertFalse(canReadEnvironment("import PackageDescription\nlet package = Package(name: \"A\")"))
        XCTAssertFalse(canReadEnvironment("import PackageDescription\nimport CompilerPluginSupport"))
        XCTAssertFalse(canReadEnvironment("@preconcurrency import struct PackageDescription.Package"))
        XCTAssertFalse(canReadEnvironment("import PackageDescription\n#if canImport(Foundation)\n#endif"))

        XCTAssertTrue(canReadEnvironment("import PackageDescription\nlet e = Context.environment"))
        XCTAssertTrue(canReadEnvironment("import PackageDescription\nimport Foundation"))
        XCTAssertTrue(canReadEnvironment("import PackageDescription; import Glibc"))
        XCTAssertTrue(canReadEnvironment("import PackageDescription\nimport class Foundation.ProcessInfo"))
        XCTAssertTrue(canReadEnvironment("import PackageDescription\nimport"))
    }

    func testCacheDoNotInvalidationExpectedEnv() async throws {
        try await testWithTemporaryDirectory { path in
            let fileSystem = InMemoryFileSystem()
            let observability = ObservabilitySystem.makeForTesting()

            let manifestPath = path.appending(components: "pkg", "Package.swift")
            try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription
                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: []),
                        ]
                    )
                    """
            )

            let delegate = ManifestTestDelegate()

            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                cacheDir: path,
                delegate: delegate
            )

            func check(loader: ManifestLoader, expectCached: Bool) async throws {
                delegate.clear()

                let manifest = try await XCTAsyncUnwrap(try await loader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(manifestPath.parentDirectory),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                ))

                XCTAssertNoDiagnostics(observability.diagnostics)
                await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                XCTAssertEqual(manifest.displayName, "Trivial")
                XCTAssertEqual(manifest.targets[0].name, "foo")
            }

            try await check(loader: manifestLoader, expectCached: false)
            try await check(loader: manifestLoader, expectCached: true)

            for key in EnvironmentKey.nonCachable {
                try await Environment.makeCustom([key: UUID().uuidString]) {
                    try await check(loader: manifestLoader, expectCached: true)
                }
            }

            try await check(loader: manifestLoader, expectCached: true)
        }
    }

    func testSQLiteCacheHappyCase() throws {
        try testWithTemporaryDirectory { tmpPath in
            let path = tmpPath.appending("test.db")
            let storage = SQLiteBackedCache<ManifestLoader.EvaluationResult>(tableName: "manifests", path: path)
            defer { XCTAssertNoThrow(try storage.close()) }

            let mockManifests = try makeMockManifests(fileSystem: localFileSystem, rootPath: tmpPath)
            try mockManifests.forEach { key, manifest in
                _ = try storage.put(key: key.sha256Checksum, value: manifest)
            }

            try mockManifests.forEach { key, manifest in
                let result = try storage.get(key: key.sha256Checksum)
                XCTAssertEqual(result?.manifestJSON, manifest.manifestJSON)
            }

            guard case .path(let storagePath) = storage.location else {
                return XCTFail("invalid location \(storage.location)")
            }

            XCTAssertTrue(storage.fileSystem.exists(storagePath), "expected file to be written")
        }
    }

    func testInMemoryCacheHappyCase() async throws {
        let content = """
            import PackageDescription
            let package = Package(
               name: "Root",
               dependencies: [
                   .package(url: "https://scm.com/foo", from: "1.0.0"),
                   .package(url: "https://scm.com/bar", from: "2.1.0")
               ]
            )
            """

        let manifestLoader = ManifestLoader(
            toolchain: try UserToolchain.default,
            cacheDir: .none,
            delegate: .none
        )

        let packageURL = "https://scm.com/\(UUID().uuidString)/foo"

        do {
            let observability = ObservabilitySystem.makeForTesting()
            let (manifest, validationDiagnostics) = try await PackageDescriptionLoadingTests.loadAndValidateManifest(
                content,
                toolsVersion: .current,
                packageKind: .remoteSourceControl(.init(packageURL)),
                manifestLoader: manifestLoader,
                observabilityScope: observability.topScope
            )

            // first time should not come from cache
            testDiagnostics(observability.diagnostics, problemsOnly: false) { result in
                result.check(
                    diagnostic: .regex("evaluating manifest for .*"),
                    severity: .debug
                )
            }
            XCTAssertNoDiagnostics(validationDiagnostics)

            let deps = Dictionary(uniqueKeysWithValues: manifest.dependencies.map{ ($0.identity.description, $0) })
            XCTAssertEqual(deps["foo"], .remoteSourceControl(url: "https://scm.com/foo", requirement: .upToNextMajor(from: "1.0.0")))
            XCTAssertEqual(deps["bar"], .remoteSourceControl(url: "https://scm.com/bar", requirement: .upToNextMajor(from: "2.1.0")))
        }

        // second time should come from in-memory cache
        do {
            let observability = ObservabilitySystem.makeForTesting()
            let (manifest, validationDiagnostics) = try await PackageDescriptionLoadingTests.loadAndValidateManifest(
                content,
                toolsVersion: .current,
                packageKind: .remoteSourceControl(.init(packageURL)),
                manifestLoader: manifestLoader,
                observabilityScope: observability.topScope
            )

            testDiagnostics(observability.diagnostics, problemsOnly: false) { result in
                result.check(
                    diagnostic: .regex("loading manifest .* from memory cache"),
                    severity: .debug
                )
            }
            XCTAssertNoDiagnostics(validationDiagnostics)

            let deps = Dictionary(uniqueKeysWithValues: manifest.dependencies.map{ ($0.identity.description, $0) })
            XCTAssertEqual(deps["foo"], .remoteSourceControl(url: "https://scm.com/foo", requirement: .upToNextMajor(from: "1.0.0")))
            XCTAssertEqual(deps["bar"], .remoteSourceControl(url: "https://scm.com/bar", requirement: .upToNextMajor(from: "2.1.0")))
        }

        // change location and make sure not coming from cache (rdar://73462555)
        let newPackageURL = "https://scm.com/\(UUID().uuidString)/foo"
        do {
            let observability = ObservabilitySystem.makeForTesting()
            let (manifest, validationDiagnostics) = try await PackageDescriptionLoadingTests.loadAndValidateManifest(
                content,
                toolsVersion: .current,
                packageKind: .remoteSourceControl(.init(newPackageURL)),
                manifestLoader: manifestLoader,
                observabilityScope: observability.topScope
            )

            testDiagnostics(observability.diagnostics, problemsOnly: false) { result in
                result.check(
                    diagnostic: .regex("evaluating manifest for .*"),
                    severity: .debug
                )
            }
            XCTAssertNoDiagnostics(validationDiagnostics)

            let deps = Dictionary(uniqueKeysWithValues: manifest.dependencies.map{ ($0.identity.description, $0) })
            XCTAssertEqual(deps["foo"], .remoteSourceControl(url: "https://scm.com/foo", requirement: .upToNextMajor(from: "1.0.0")))
            XCTAssertEqual(deps["bar"], .remoteSourceControl(url: "https://scm.com/bar", requirement: .upToNextMajor(from: "2.1.0")))
        }

        // second time should come from in-memory cache
        do {
            let observability = ObservabilitySystem.makeForTesting()
            let (manifest, validationDiagnostics) = try await PackageDescriptionLoadingTests.loadAndValidateManifest(
                content,
                toolsVersion: .current,
                packageKind: .remoteSourceControl(.init(newPackageURL)),
                manifestLoader: manifestLoader,
                observabilityScope: observability.topScope
            )

            testDiagnostics(observability.diagnostics, problemsOnly: false) { result in
                result.check(
                    diagnostic: .regex("loading manifest .* from memory cache"),
                    severity: .debug
                )
            }
            XCTAssertNoDiagnostics(validationDiagnostics)

            let deps = Dictionary(uniqueKeysWithValues: manifest.dependencies.map{ ($0.identity.description, $0) })
            XCTAssertEqual(deps["foo"], .remoteSourceControl(url: "https://scm.com/foo", requirement: .upToNextMajor(from: "1.0.0")))
            XCTAssertEqual(deps["bar"], .remoteSourceControl(url: "https://scm.com/bar", requirement: .upToNextMajor(from: "2.1.0")))
        }
    }

    func testCacheInvalidationOnGitDirectoryCreation() async throws {
        try await testWithTemporaryDirectory { path in
            let fileSystem = localFileSystem
            let observability = ObservabilitySystem.makeForTesting()

            let manifestPath = path.appending(components: "pkg", "Package.swift")
            try fileSystem.createDirectory(manifestPath.parentDirectory, recursive: true)
            try fileSystem.writeFileContents(
                manifestPath,
                string: """
                    import PackageDescription
                    let package = Package(
                        name: "Trivial",
                        targets: [
                            .target(
                                name: "foo",
                                dependencies: []),
                        ]
                    )
                    """
            )

            let delegate = ManifestTestDelegate()

            let manifestLoader = ManifestLoader(
                toolchain: try UserToolchain.default,
                useInMemoryCache: false,
                cacheDir: path,
                delegate: delegate
            )

            func check(loader: ManifestLoader, expectCached: Bool) async throws {
                delegate.clear()

                let manifest = try await XCTAsyncUnwrap(try await loader.load(
                    manifestPath: manifestPath,
                    packageKind: .root(manifestPath.parentDirectory),
                    toolsVersion: .current,
                    fileSystem: fileSystem,
                    observabilityScope: observability.topScope
                ))

                XCTAssertNoDiagnostics(observability.diagnostics)
                await XCTAssertAsyncEqual(await delegate.loaded(), [manifestPath])
                await XCTAssertAsyncEqual(await delegate.parsed().count, expectCached ? 0 : 1)
                XCTAssertEqual(manifest.displayName, "Trivial")
                XCTAssertEqual(manifest.targets[0].name, "foo")
            }

            try await check(loader: manifestLoader, expectCached: false)
            try await check(loader: manifestLoader, expectCached: true)

            let repo = GitRepository(path: manifestPath.parentDirectory)
            try repo.create()
            try repo.stage(file: manifestPath.pathString)
            try repo.commit(message: "initial")

            try await check(loader: manifestLoader, expectCached: false)
            try await check(loader: manifestLoader, expectCached: true)

            await manifestLoader.purgeCache(observabilityScope: observability.topScope)
            XCTAssertNoDiagnostics(observability.diagnostics)
            try fileSystem.removeFileTree(path)
        }
    }
}

private func makeMockManifests(
    fileSystem: FileSystem,
    rootPath: AbsolutePath,
    count: Int = Int.random(in: 50 ..< 100)
) throws -> [ManifestLoader.CacheKey: ManifestLoader.EvaluationResult] {
    var manifests = [ManifestLoader.CacheKey: ManifestLoader.EvaluationResult]()
    for index in 0 ..< count {
        let packagePath = rootPath.appending("\(index)")
        let manifestPath = packagePath.appending("Package.swift")

        try fileSystem.createDirectory(packagePath, recursive: true)
        try fileSystem.writeFileContents(
            manifestPath,
            string: """
            import PackageDescription
            let package = Package(
            name: "Trivial-\(index)",
                targets: [
                    .target(
                        name: "foo-\(index)",
                        dependencies: []),

            )
            """
        )
        let key = try ManifestLoader.CacheKey(
            packageIdentity: PackageIdentity(path: packagePath),
            packageLocation: packagePath.pathString,
            manifestPath: manifestPath,
            toolsVersion: ToolsVersion.current,
            env: [:],
            swiftpmVersion: SwiftVersion.current.displayString,
            extraManifestFlags: [],
            fileSystem: fileSystem
        )
        manifests[key] = ManifestLoader.EvaluationResult(
            compilerOutput: "mock-output-\(index)",
            manifestJSON: "{ 'name': 'mock-manifest-\(index)' }"
        )
    }

    return manifests
}
