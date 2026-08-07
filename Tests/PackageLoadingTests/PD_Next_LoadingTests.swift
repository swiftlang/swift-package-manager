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

    // MARK: - Product deprecation (SE-0565)

    func testProductDeprecationOnLibraryWithSamePackageReplacement() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .library(
                        name: "Old",
                        targets: ["Old"],
                        availability: .deprecated(
                            reason: "Use New instead.",
                            replacement: .renamed("New")
                        )
                    ),
                ],
                targets: [
                    .target(name: "Old"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        XCTAssertEqual(product.name, "Old")
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertEqual(deprecation.reason, "Use New instead.")
        XCTAssertEqual(deprecation.replacement, .renamed("New"))
    }

    func testProductDeprecationOnLibraryWithCrossPackageReplacement() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .library(
                        name: "Old",
                        targets: ["Old"],
                        availability: .deprecated(
                            reason: "Migrate to OtherPkg.",
                            replacement: .renamed("OtherProduct", in: .registry(id: "other-pkg"))
                        )
                    ),
                ],
                targets: [
                    .target(name: "Old"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertEqual(
            deprecation.replacement,
            .renamed("OtherProduct", package: .registry(id: "other-pkg"))
        )
    }

    func testProductDeprecationOnLibraryWithCrossPackageURLReplacement() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .library(
                        name: "Old",
                        targets: ["Old"],
                        availability: .deprecated(
                            reason: "Migrate to OtherPkg.",
                            replacement: .renamed("OtherProduct", in: .url("https://example.com/other-pkg"))
                        )
                    ),
                ],
                targets: [
                    .target(name: "Old"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertEqual(
            deprecation.replacement,
            .renamed("OtherProduct", package: .url("https://example.com/other-pkg"))
        )
    }

    func testProductDeprecationOnLibraryWithoutReplacement() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .library(
                        name: "Old",
                        targets: ["Old"],
                        availability: .deprecated(
                            reason: "Retired with no replacement."
                        )
                    ),
                ],
                targets: [
                    .target(name: "Old"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertEqual(deprecation.reason, "Retired with no replacement.")
        XCTAssertNil(deprecation.replacement)
    }

    func testProductDeprecationOnLibraryWithEmptyDeprecated() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .library(
                        name: "Old",
                        targets: ["Old"],
                        availability: .deprecated()
                    ),
                ],
                targets: [
                    .target(name: "Old"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(content, observabilityScope: observability.topScope)
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertNil(deprecation.reason)
        XCTAssertNil(deprecation.replacement)
    }

    func testProductDeprecationOnExecutable() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .executable(
                        name: "old-tool",
                        targets: ["old-tool"],
                        availability: .deprecated(
                            reason: "Use new-tool instead.",
                            replacement: .renamed("new-tool", in: .registry(id: "tools"))
                        )
                    ),
                ],
                targets: [
                    .executableTarget(name: "old-tool"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        XCTAssertEqual(product.type, .executable)
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertEqual(deprecation.reason, "Use new-tool instead.")
        XCTAssertEqual(
            deprecation.replacement,
            .renamed("new-tool", package: .registry(id: "tools"))
        )
    }

    func testProductDeprecationOnPlugin() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .plugin(
                        name: "OldPlugin",
                        targets: ["OldPlugin"],
                        availability: .deprecated(
                            reason: "Use NewPlugin instead.",
                            replacement: .renamed("NewPlugin")
                        )
                    ),
                ],
                targets: [
                    .plugin(
                        name: "OldPlugin",
                        capability: .command(intent: .custom(verb: "old", description: "old plugin"))
                    ),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        XCTAssertEqual(product.type, .plugin)
        let deprecation = try XCTUnwrap(product.deprecation)
        XCTAssertEqual(deprecation.replacement, .renamed("NewPlugin"))
    }

    func testProductWithDefaultAvailabilityHasNilDeprecation() async throws {
        let content = """
            import PackageDescription
            let package = Package(
                name: "Test",
                products: [
                    .library(name: "Foo", targets: ["Foo"]),
                ],
                targets: [
                    .target(name: "Foo"),
                ]
            )
            """
        let observability = ObservabilitySystem.makeForTesting()
        let (manifest, _) = try await loadAndValidateManifest(
            content,
            toolsVersion: .vNext,
            observabilityScope: observability.topScope,
        )
        XCTAssertNoDiagnostics(observability.diagnostics)

        let product = try XCTUnwrap(manifest.products.first)
        XCTAssertNil(product.deprecation)
    }
}
