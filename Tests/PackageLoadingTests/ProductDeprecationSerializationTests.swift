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

import Foundation
import PackageModel
import Testing

@testable import PackageLoading

@Suite(
    .tags(
        .TestSize.small,
        .FunctionalArea.Manifest,
        .Feature.Deprecation,
    ),
)
struct ProductDeprecationSerializationTests {

    // MARK: - Serialization.Product.Deprecation.Replacement wire format

    @Test
    func replacementSamePackageEncodesToWireFormat() throws {
        let replacement: Serialization.Product.Deprecation.Replacement = .renamed("NewName")
        let encoded = try JSONEncoder().encode(replacement)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["kind"] as? String == "renamed")
        #expect(json["product"] as? String == "NewName")
        #expect(json["package"] == nil)
    }

    @Test
    func replacementCrossPackageEncodesToWireFormat() throws {
        let replacement: Serialization.Product.Deprecation.Replacement = .renamed(
            "prod",
            package: .registry(id: "pkg"),
        )
        let encoded = try JSONEncoder().encode(replacement)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["kind"] as? String == "renamed")
        #expect(json["product"] as? String == "prod")
        let package = try #require(json["package"] as? [String: Any])
        #expect(package["kind"] as? String == "registry")
        #expect(package["id"] as? String == "pkg")
    }

    @Test
    func replacementSamePackageDecodesFromWireFormat() throws {
        let json = #"{"kind":"renamed","product":"NewName"}"#
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.Replacement.self,
            from: data,
        )
        guard case .renamed(let product, let package) = decoded else {
            Issue.record("expected .renamed case, got \(decoded)")
            return
        }
        #expect(product == "NewName")
        #expect(package == nil)
    }

    @Test
    func replacementCrossPackageDecodesFromWireFormat() throws {
        let json = #"{"kind":"renamed","product":"prod","package":{"kind":"registry","id":"pkg"}}"#
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.Replacement.self,
            from: data,
        )
        guard case .renamed(let product, let package) = decoded else {
            Issue.record("expected .renamed case, got \(decoded)")
            return
        }
        #expect(product == "prod")
        #expect(package == .registry(id: "pkg"))
    }

    @Test
    func replacementSamePackageRoundTrips() throws {
        let original: Serialization.Product.Deprecation.Replacement = .renamed("Foo")
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.Replacement.self,
            from: encoded,
        )
        guard case .renamed(let product, let package) = decoded else {
            Issue.record("expected .renamed case, got \(decoded)")
            return
        }
        #expect(product == "Foo")
        #expect(package == nil)
    }

    @Test
    func replacementCrossPackageRoundTrips() throws {
        let original: Serialization.Product.Deprecation.Replacement = .renamed(
            "q",
            package: .url("https://example.com/p"),
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.Replacement.self,
            from: encoded,
        )
        guard case .renamed(let product, let package) = decoded else {
            Issue.record("expected .renamed case, got \(decoded)")
            return
        }
        #expect(product == "q")
        #expect(package == .url("https://example.com/p"))
    }

    // MARK: - Serialization.Product.Deprecation Codable

    @Test
    func deprecationWithReasonAndReplacementRoundTrips() throws {
        let original = Serialization.Product.Deprecation(
            reason: "Use New instead.",
            replacement: .renamed("New"),
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.self,
            from: encoded,
        )
        #expect(decoded.reason == "Use New instead.")
        let replacement = try #require(decoded.replacement)
        guard case .renamed(let product, let package) = replacement else {
            Issue.record("expected .renamed replacement, got \(replacement)")
            return
        }
        #expect(product == "New")
        #expect(package == nil)
    }

    @Test
    func deprecationWithReasonOnlyRoundTrips() throws {
        let original = Serialization.Product.Deprecation(
            reason: "Retired.",
            replacement: nil,
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.self,
            from: encoded,
        )
        #expect(decoded.reason == "Retired.")
        #expect(decoded.replacement == nil)
    }

    @Test
    func deprecationEmptyRoundTrips() throws {
        let original = Serialization.Product.Deprecation(
            reason: nil,
            replacement: nil,
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            Serialization.Product.Deprecation.self,
            from: encoded,
        )
        #expect(decoded.reason == nil)
        #expect(decoded.replacement == nil)
    }

    // MARK: - Wire → model conversion (Serialization.Product → ProductDescription)

    @Test
    func wireProductWithoutDeprecationConvertsToModelWithNilDeprecation() throws {
        let wire = makeWireProduct(
            name: "Foo",
            productType: .library(type: .automatic),
            deprecation: nil,
        )
        let model = try ProductDescription(wire)
        #expect(model.name == "Foo")
        #expect(model.deprecation == nil)
    }

    @Test
    func wireProductWithSamePackageReplacementConvertsToModel() throws {
        let wire = makeWireProduct(
            name: "OldLib",
            productType: .library(type: .automatic),
            deprecation: .init(
                reason: "Use NewLib instead.",
                replacement: .renamed("NewLib"),
            ),
        )
        let model = try ProductDescription(wire)
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.reason == "Use NewLib instead.")
        #expect(deprecation.replacement == .renamed("NewLib"))
    }

    @Test
    func wireProductWithCrossPackageReplacementConvertsToModel() throws {
        let wire = makeWireProduct(
            name: "old-tool",
            productType: .executable,
            deprecation: .init(
                reason: "Migrate to new-tool.",
                replacement: .renamed("new-tool", package: .registry(id: "tools")),
            ),
        )
        let model = try ProductDescription(wire)
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.reason == "Migrate to new-tool.")
        #expect(deprecation.replacement == .renamed("new-tool", package: .registry(id: "tools")))
    }

    @Test
    func wireProductWithCrossPackageURLReplacementConvertsToModel() throws {
        let wire = makeWireProduct(
            name: "old-tool",
            productType: .executable,
            deprecation: .init(
                reason: "Migrate to new-tool.",
                replacement: .renamed("new-tool", package: .url("https://example.com/tools")),
            ),
        )
        let model = try ProductDescription(wire)
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.replacement == .renamed("new-tool", package: .url("https://example.com/tools")))
    }

    @Test
    func wireProductWithNoReplacementConvertsToModel() throws {
        let wire = makeWireProduct(
            name: "Retired",
            productType: .library(type: .automatic),
            deprecation: .init(
                reason: "Gone.",
                replacement: nil,
            ),
        )
        let model = try ProductDescription(wire)
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.reason == "Gone.")
        #expect(deprecation.replacement == nil)
    }

    @Test
    func wireProductWithEmptyDeprecationConvertsToModel() throws {
        let wire = makeWireProduct(
            name: "Foo",
            productType: .library(type: .automatic),
            deprecation: .init(
                reason: nil,
                replacement: nil,
            ),
        )
        let model = try ProductDescription(wire)
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.reason == nil)
        #expect(deprecation.replacement == nil)
    }

    @Test
    func wirePluginProductWithDeprecationConvertsToModel() throws {
        let wire = makeWireProduct(
            name: "OldPlugin",
            productType: .plugin,
            deprecation: .init(
                reason: nil,
                replacement: .renamed("NewPlugin"),
            ),
        )
        let model = try ProductDescription(wire)
        #expect(model.type == .plugin)
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.reason == nil)
        #expect(deprecation.replacement == .renamed("NewPlugin"))
    }

    // MARK: - End-to-end wire → JSON → wire → model

    @Test
    func fullPipelineEndToEnd() throws {
        let originalWire = makeWireProduct(
            name: "OldLib",
            productType: .library(type: .automatic),
            deprecation: .init(
                reason: "Use NewLib instead.",
                replacement: .renamed("NewLib"),
            ),
        )

        let jsonData = try JSONEncoder().encode(originalWire)
        let decodedWire = try JSONDecoder().decode(Serialization.Product.self, from: jsonData)
        let model = try ProductDescription(decodedWire)

        #expect(model.name == "OldLib")
        let deprecation = try #require(model.deprecation)
        #expect(deprecation.reason == "Use NewLib instead.")
        #expect(deprecation.replacement == .renamed("NewLib"))
    }

    // MARK: - Helpers

    /// Constructs a `Serialization.Product` value across both `ENABLE_APPLE_PRODUCT_TYPES`
    /// build configurations so tests compile whether or not the flag is defined.
    private func makeWireProduct(
        name: String,
        productType: Serialization.Product.ProductType,
        deprecation: Serialization.Product.Deprecation?,
    ) -> Serialization.Product {
        #if ENABLE_APPLE_PRODUCT_TYPES
        return Serialization.Product(
            name: name,
            targets: [name],
            productType: productType,
            deprecation: deprecation,
            settings: [],
        )
        #else
        return Serialization.Product(
            name: name,
            targets: [name],
            productType: productType,
            deprecation: deprecation,
        )
        #endif
    }
}
