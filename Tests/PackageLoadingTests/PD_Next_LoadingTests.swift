//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import PackageLoading
import PackageModel
import _InternalTestSupport
import XCTest
import Testing

final class PackageDescriptionNextLoadingTests: PackageDescriptionLoadingTests {
    override var toolsVersion: ToolsVersion {
        .vNext
    }

    func testImplicitFoundationImportFails() async throws {
        let content = """
            import PackageDescription

            _ = FileManager.default

            let package = Package(name: "MyPackage")
            """

        let observability = ObservabilitySystem.makeForTesting()
        await XCTAssertAsyncThrowsError(try await loadAndValidateManifest(content, observabilityScope: observability.topScope), "expected error") {
            if case ManifestParseError.invalidManifestFormat(let error, _, _) = $0 {
                XCTAssertMatch(error, .contains("cannot find 'FileManager' in scope"))
            } else {
                XCTFail("unexpected error: \($0)")
            }
        }
    }

    func testAnyAppleOSPlatform() async throws {
        do {
            let content = """
                import PackageDescription
                let package = Package(
                   name: "Foo",
                   platforms: [
                       .anyAppleOS(.v26), .driverKit(.v27),
                   ]
                )
                """

            let observability = ObservabilitySystem.makeForTesting()
            let (manifest, validationDiagnostics) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
            XCTAssertNoDiagnostics(observability.diagnostics)
            XCTAssertNoDiagnostics(validationDiagnostics)

            XCTAssertEqual(manifest.platforms, [
                PlatformDescription(name: "driverkit", version: "27.0"),
                PlatformDescription(name: "macos", version: "26.0"),
                PlatformDescription(name: "maccatalyst", version: "26.0"),
                PlatformDescription(name: "ios", version: "26.0"),
                PlatformDescription(name: "tvos", version: "26.0"),
                PlatformDescription(name: "watchos", version: "26.0"),
                PlatformDescription(name: "visionos", version: "26.0"),
            ])
        }

        do {
            let content = """
                import PackageDescription
                let package = Package(
                   name: "Foo",
                   platforms: [
                       .macOS(.v27), .anyAppleOS(.v26), .iOS(.v27),
                   ]
                )
                """

            let observability = ObservabilitySystem.makeForTesting()
            let (manifest, validationDiagnostics) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
            XCTAssertNoDiagnostics(observability.diagnostics)
            XCTAssertNoDiagnostics(validationDiagnostics)

            XCTAssertEqual(manifest.platforms, [
                PlatformDescription(name: "macos", version: "27.0"),
                PlatformDescription(name: "ios", version: "27.0"),
                PlatformDescription(name: "maccatalyst", version: "26.0"),
                PlatformDescription(name: "tvos", version: "26.0"),
                PlatformDescription(name: "watchos", version: "26.0"),
                PlatformDescription(name: "visionos", version: "26.0"),
            ])
        }

        do {
            let content = """
                import PackageDescription
                let package = Package(
                   name: "Foo",
                   platforms: [
                       .anyAppleOS("18.0"),
                   ]
                )
                """

            let observability = ObservabilitySystem.makeForTesting()
            await XCTAssertAsyncThrowsError(try await loadAndValidateManifest(content, observabilityScope: observability.topScope), "expected error") { error in
                if case ManifestParseError.runtimeManifestErrors(let errors) = error {
                    XCTAssertEqual(errors, ["invalid anyAppleOS version 18.0; the minimum major version should be 26"])
                } else {
                    XCTFail("unexpected error: \(error)")
                }
            }
        }

        do {
            let content = """
                import PackageDescription
                let package = Package(
                   name: "Foo",
                   platforms: [
                       .anyAppleOS(.v26), .anyAppleOS(.v27),
                   ]
                )
                """

            let observability = ObservabilitySystem.makeForTesting()
            await XCTAssertAsyncThrowsError(try await loadAndValidateManifest(content, observabilityScope: observability.topScope), "expected error") { error in
                if case ManifestParseError.runtimeManifestErrors(let errors) = error {
                    XCTAssertEqual(errors, ["found multiple declarations for the platform: anyAppleOS"])
                } else {
                    XCTFail("unexpected error: \(error)")
                }
            }
        }
    }

    func testAnyAppleOSCondition() async throws {
        let content = """
            import PackageDescription
            let package = Package(
               name: "Foo",
               targets: [
                   .target(name: "Foo", swiftSettings: [.define("APPLE", .when(platforms: [.anyAppleOS]))]),
               ]
            )
            """

        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, validationDiagnostics) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
        XCTAssertNoDiagnostics(observability.diagnostics)
        XCTAssertNoDiagnostics(validationDiagnostics)

        XCTAssertEqual(manifest.targets[0].settings[0].condition, PackageConditionDescription(platformNames: ["anyappleos"]))
    }

    func testConditionalPluginUsage() async throws {
        let content = """
            import PackageDescription
            let package = Package(
               name: "Foo",
               traits: ["Lint"],
               dependencies: [
                   .package(url: "https://example.com/swiftlint-plugins.git", from: "1.0.0"),
               ],
               targets: [
                   .plugin(name: "Generator", capability: .buildTool()),
                   .target(
                       name: "Foo",
                       plugins: [
                           .plugin(
                               name: "SwiftLintBuildToolPlugin",
                               package: "swiftlint-plugins",
                               condition: .when(hostPlatforms: [.macOS], traits: ["Lint"])
                           ),
                           .plugin(name: "Generator", condition: .when(platforms: [.iOS, .linux])),
                           .plugin(name: "Generator", condition: .when(platforms: [.android], hostPlatforms: [.linux])),
                           .plugin(name: "Generator", condition: nil),
                           .plugin(name: "Generator", condition: .when(hostPlatforms: [])),
                       ]
                   ),
               ]
            )
            """

        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, validationDiagnostics) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
        XCTAssertNoDiagnostics(observability.diagnostics)
        XCTAssertNoDiagnostics(validationDiagnostics)

        let foo = try XCTUnwrap(manifest.targetMap["Foo"])
        XCTAssertEqual(foo.pluginUsages, [
            .plugin(
                name: "SwiftLintBuildToolPlugin",
                package: "swiftlint-plugins",
                condition: .init(hostPlatformNames: ["macos"], traits: ["Lint"])
            ),
            .plugin(name: "Generator", package: nil, condition: .init(platformNames: ["ios", "linux"])),
            .plugin(name: "Generator", package: nil, condition: .init(platformNames: ["android"], hostPlatformNames: ["linux"])),
            // A nil condition, and a condition with only empty filters, are the same as no condition.
            .plugin(name: "Generator", package: nil),
            .plugin(name: "Generator", package: nil),
        ])
    }

    func testHostPlatformsConditionOnTargetDependency() async throws {
        let content = """
            import PackageDescription
            let package = Package(
               name: "Foo",
               targets: [
                   .target(name: "Bar"),
                   .target(
                       name: "Foo",
                       dependencies: [
                           .target(name: "Bar", condition: .when(hostPlatforms: [.macOS])),
                       ]
                   ),
               ]
            )
            """

        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, validationDiagnostics) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
        XCTAssertNoDiagnostics(observability.diagnostics)
        XCTAssertNoDiagnostics(validationDiagnostics)

        let foo = try XCTUnwrap(manifest.targetMap["Foo"])
        XCTAssertEqual(foo.dependencies, [.target(name: "Bar", condition: .init(hostPlatformNames: ["macos"]))])
    }

    func testConditionalPluginUsageNeedsNewToolsVersion() async throws {
        let content = """
            import PackageDescription
            let package = Package(
               name: "Foo",
               targets: [
                   .plugin(name: "Generator", capability: .buildTool()),
                   .target(name: "Foo", plugins: [.plugin(name: "Generator", condition: .when(hostPlatforms: [.macOS]))]),
               ]
            )
            """

        let observability = ObservabilitySystem.makeForTesting()
        await XCTAssertAsyncThrowsError(
            try await loadAndValidateManifest(content, toolsVersion: .v6_5, observabilityScope: observability.topScope),
            "expected error"
        ) { error in
            if case ManifestParseError.invalidManifestFormat(let message, _, _) = error {
                XCTAssertMatch(message, .contains("is unavailable"))
            } else {
                XCTFail("unexpected error: \(error)")
            }
        }
    }
}
