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

import Testing
import _InternalTestSupport

import struct SPMBuildCore.BuildSystemProvider

extension PackageCommandTests.PackageResolveCommandTests {

    @Suite(
        .tags(
            .Feature.Deprecation,
        ),
    )
    struct ProductDeprecation {

        @Test(
            arguments: SupportedBuildSystemOnAllPlatforms,
        )
        func resolveEmitsWarningForConsumerOfDeprecatedProduct(
            buildSystem: BuildSystemProvider.Kind,
        ) async throws {
            try await fixture(name: "Miscellaneous/DeprecatedProducts/") { fixturePath in
                await expectThrowsCommandExecutionError(
                    try await executeSwiftPackage(
                        fixturePath.appending("consumer"),
                        configuration: .debug,
                        buildSystem: buildSystem,
                    )
                ) { error in
                    #expect(
                        error.stderr.contains(
                            "error: 'consumer': target 'MyLib' depends on product 'PaperExperimental' from package 'producer' which is deprecated: PaperExperimental is going away with no replacement.",
                        ),
                        "stdout:\n\(error.stdout)",
                    )
                     #expect(
                        error.stderr.contains(
                            "warning: 'consumer': target 'MyApp' depends on product 'PaperLegacy' from package 'producer' which is deprecated: PaperLegacy is superseded by Paper. Use 'Paper' instead."
                        ),
                        "stdout:\n\(error.stdout)",
                    )
               }
            }
        }

        @Test(
            arguments: SupportedBuildSystemOnAllPlatforms,
        )
        func resolveEscalatesToErrorViaXswiftcWarningsAsErrors(
            buildSystem: BuildSystemProvider.Kind,
        ) async throws {
            try await fixture(name: "Miscellaneous/DeprecatedProducts/") { fixturePath in
                await expectThrowsCommandExecutionError(
                    try await executeSwiftPackage(
                        fixturePath.appending("consumer"),
                        configuration: .debug,
                        extraArgs: [
                            "resolve",
                            "-Xswiftc", "-warnings-as-errors",
                        ],
                        buildSystem: buildSystem,
                    )
                ) { error in
                    #expect(
                        error.stderr.contains(
                            "error: 'consumer': target 'MyApp' depends on product 'PaperLegacy' from package 'producer' which is deprecated: PaperLegacy is superseded by Paper. Use 'Paper' instead."
                        ),
                        "stdout:\n\(error.stdout)",
                    )
                }
            }
        }

        @Test(
            arguments: SupportedBuildSystemOnAllPlatforms,
        )
        func resolveDoesNotWarnForNonConsumingPackage(
            buildSystem: BuildSystemProvider.Kind,
        ) async throws {
            try await fixture(name: "Miscellaneous/DeprecatedProducts/producer") { fixturePath in
                let (stdout, stderr) = try await executeSwiftPackage(
                    fixturePath,
                    configuration: .debug,
                    extraArgs: ["resolve"],
                    buildSystem: buildSystem,
                )
                #expect(
                    stderr.contains("is deprecated") == false,
                    "stderr:\n\(stdout)",
                )
                #expect(
                    stdout.contains("is deprecated") == false,
                    "stderr:\n\(stderr)",
                )
            }
        }

        @Test(
            arguments: SupportedBuildSystemOnAllPlatforms,
        )
        func resolveDoesNotWarnAboutProducersOwnProducts(
            buildSystem: BuildSystemProvider.Kind,
        ) async throws {
            // Resolving the producer package should NOT emit a deprecation
            // diagnostic for any of its OWN products because no producer target
            // depends on them via `.product()`. A diagnostic about
            // OldThirdParty (which the producer's `Paper` target does consume)
            // is acceptable.
            try await fixture(name: "Miscellaneous/DeprecatedProducts/") { fixturePath in
                let (_, stderr) = try await executeSwiftPackage(
                    fixturePath.appending("producer"),
                    configuration: .debug,
                    extraArgs: ["resolve"],
                    buildSystem: buildSystem,
                )
                for productName in ["PaperLegacy", "PaperExperimental", "paper-tool-old"] {
                    #expect(
                        stderr.contains("product '\(productName)' from package 'producer' is unsupported") == false,
                        "producer should not warn about its own product '\(productName)'\nstderr:\n\(stderr)",
                    )
                }
            }
        }
    }


}
