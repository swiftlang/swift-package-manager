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

@Suite(
    .tags(
        .TestSize.small,
        .FunctionalArea.Manifest,
        .Feature.Deprecation,
    ),
)
struct ProductDeprecationTests {

    // MARK: - ProductDescription.deprecation storage

    @Test
    func productDescriptionWithoutDeprecation() throws {
        let product = try ProductDescription(name: "Foo", type: .library(.automatic), targets: ["Foo"])
        #expect(product.deprecation == nil)
    }

    @Test
    func productDescriptionWithDeprecationRenamed() throws {
        let deprecation = ProductDeprecation(
            reason: "Use Bar instead.",
            replacement: .renamed("Bar")
        )
        let product = try ProductDescription(
            name: "Foo",
            type: .library(.automatic),
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let productDeprecation = try #require(product.deprecation)
        #expect(productDeprecation.reason == "Use Bar instead.")
        #expect(productDeprecation.replacement == .renamed("Bar"))
    }

    @Test
    func productDescriptionWithDeprecationInOtherPackage() throws {
        let deprecation = ProductDeprecation(
            reason: "Migrate to other-package.",
            replacement: .renamed("OtherProduct", package: .registry(id: "other-package"))
        )
        let product = try ProductDescription(
            name: "Foo",
            type: .library(.automatic),
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let productDeprecation = try #require(product.deprecation)
        #expect(productDeprecation.replacement == .renamed("OtherProduct", package: .registry(id: "other-package")))
    }

    @Test
    func productDescriptionWithDeprecationInOtherPackageByURL() throws {
        let deprecation = ProductDeprecation(
            reason: "Migrate to other-package.",
            replacement: .renamed("OtherProduct", package: .url("https://example.com/other-package"))
        )
        let product = try ProductDescription(
            name: "Foo",
            type: .library(.automatic),
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let productDeprecation = try #require(product.deprecation)
        #expect(
            productDeprecation.replacement == .renamed(
                "OtherProduct",
                package: .url("https://example.com/other-package"),
            ),
        )
    }

    @Test
    func productDescriptionWithDeprecationNoReasonNoReplacement() throws {
        let deprecation = ProductDeprecation(reason: nil, replacement: nil)
        let product = try ProductDescription(
            name: "Foo",
            type: .library(.automatic),
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let productDeprecation = try #require(product.deprecation)
        #expect(productDeprecation.reason == nil)
        #expect(productDeprecation.replacement == nil)
    }

    // MARK: - ProductDescription Codable round-trip

    @Test
    func productDescriptionRoundTripNoDeprecation() throws {
        let product = try ProductDescription(name: "Foo", type: .library(.automatic), targets: ["Foo"])
        let encoded = try JSONEncoder().encode(product)
        let decoded = try JSONDecoder().decode(ProductDescription.self, from: encoded)
        #expect(decoded.name == product.name)
        #expect(decoded.deprecation == nil)
    }

    @Test
    func productDescriptionRoundTripRenamedReplacement() throws {
        let deprecation = ProductDeprecation(
            reason: "Use Bar instead.",
            replacement: .renamed("Bar")
        )
        let product = try ProductDescription(
            name: "Foo",
            type: .library(.automatic),
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let encoded = try JSONEncoder().encode(product)
        let decoded = try JSONDecoder().decode(ProductDescription.self, from: encoded)

        let decodedDeprecation = try #require(decoded.deprecation)
        #expect(decodedDeprecation.reason == "Use Bar instead.")
        #expect(decodedDeprecation.replacement == .renamed("Bar"))
    }

    @Test
    func productDescriptionRoundTripCrossPackageReplacement() throws {
        let deprecation = ProductDeprecation(
            reason: "Move to other package.",
            replacement: .renamed("prod", package: .registry(id: "pkg"))
        )
        let product = try ProductDescription(
            name: "Foo",
            type: .executable,
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let encoded = try JSONEncoder().encode(product)
        let decoded = try JSONDecoder().decode(ProductDescription.self, from: encoded)
        let decodedDeprecation = try #require(decoded.deprecation)
        #expect(decodedDeprecation.replacement == .renamed("prod", package: .registry(id: "pkg")))
    }

    @Test
    func productDescriptionRoundTripNoReasonNoReplacement() throws {
        let deprecation = ProductDeprecation(reason: nil, replacement: nil)
        let product = try ProductDescription(
            name: "Foo",
            type: .library(.automatic),
            targets: ["Foo"],
            deprecation: deprecation,
        )
        let encoded = try JSONEncoder().encode(product)
        let decoded = try JSONDecoder().decode(ProductDescription.self, from: encoded)
        let decodedDeprecation = try #require(decoded.deprecation)
        #expect(decodedDeprecation.reason == nil)
        #expect(decodedDeprecation.replacement == nil)
    }

    // MARK: - Legacy JSON without deprecation field

    @Test
    func legacyJSONWithoutDeprecationFieldDecodes() throws {
        let legacyJSON = #"{"name":"Foo","targets":["Foo"],"type":{"library":["automatic"]},"settings":[]}"#
        let data = Data(legacyJSON.utf8)
        let decoded = try JSONDecoder().decode(ProductDescription.self, from: data)
        #expect(decoded.name == "Foo")
        #expect(decoded.deprecation == nil)
    }

    // MARK: - Replacement discriminated Codable wire format

    @Test
    func replacementSamePackageEncodesAsKindAndProduct() throws {
        let replacement: ProductDeprecation.Replacement = .renamed("NewName")
        let encoded = try JSONEncoder().encode(replacement)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["kind"] as? String == "renamed")
        #expect(json["product"] as? String == "NewName")
        #expect(json["package"] == nil)
    }

    @Test
    func replacementCrossPackageByRegistryEncodesAsKindProductAndPackageLocator() throws {
        let replacement: ProductDeprecation.Replacement = .renamed("prod", package: .registry(id: "pkg"))
        let encoded = try JSONEncoder().encode(replacement)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["kind"] as? String == "renamed")
        #expect(json["product"] as? String == "prod")
        let package = try #require(json["package"] as? [String: Any])
        #expect(package["kind"] as? String == "registry")
        #expect(package["id"] as? String == "pkg")
    }

    @Test
    func replacementCrossPackageByURLEncodesAsKindProductAndPackageLocator() throws {
        let replacement: ProductDeprecation.Replacement = .renamed("prod", package: .url("https://example.com/pkg"))
        let encoded = try JSONEncoder().encode(replacement)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let package = try #require(json["package"] as? [String: Any])
        #expect(package["kind"] as? String == "url")
        #expect(package["url"] as? String == "https://example.com/pkg")
    }

    @Test
    func replacementDecodesSamePackageWireFormat() throws {
        let json = #"{"kind":"renamed","product":"NewName"}"#
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(ProductDeprecation.Replacement.self, from: data)
        #expect(decoded == .renamed("NewName"))
    }

    @Test
    func replacementDecodesCrossPackageRegistryWireFormat() throws {
        let json = #"{"kind":"renamed","product":"prod","package":{"kind":"registry","id":"pkg"}}"#
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(ProductDeprecation.Replacement.self, from: data)
        #expect(decoded == .renamed("prod", package: .registry(id: "pkg")))
    }

    @Test
    func replacementDecodesCrossPackageURLWireFormat() throws {
        let json = #"{"kind":"renamed","product":"prod","package":{"kind":"url","url":"https://example.com/pkg"}}"#
        let data = Data(json.utf8)
        let decoded = try JSONDecoder().decode(ProductDeprecation.Replacement.self, from: data)
        #expect(decoded == .renamed("prod", package: .url("https://example.com/pkg")))
    }

    // MARK: - Hashable and Equatable

    @Test
    func productDeprecationEquality() {
        let a = ProductDeprecation(reason: "m", replacement: .renamed("N"))
        let b = ProductDeprecation(reason: "m", replacement: .renamed("N"))
        let c = ProductDeprecation(reason: "m", replacement: .renamed("Other"))
        #expect(a == b)
        #expect(a != c)
    }

    @Test
    func productDeprecationHashable() {
        let a = ProductDeprecation(reason: "m", replacement: .renamed("N"))
        let b = ProductDeprecation(reason: "m", replacement: .renamed("N"))
        var set = Set<ProductDeprecation>()
        set.insert(a)
        set.insert(b)
        #expect(set.count == 1)
    }
}
