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

import Basics
import Foundation
import XCTest

@testable import PackageModel

final class PackageIdentityCodableTests: XCTestCase {
    private struct Box<Value: Codable>: Codable {
        var value: Value
    }

    private func json<Value: Codable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(Box(value: value)), as: UTF8.self)
    }

    private struct EncodableBox<Value: Encodable>: Encodable {
        var value: Value
    }

    private func jsonEncodable<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(EncodableBox(value: value)), as: UTF8.self)
    }

    // MARK: identity

    func testIdentityEncodesAsItsShortName() throws {
        // URL and path based identities encode as the lowercased default name, as the legacy identity did.
        XCTAssertEqual(
            try self.json(PackageIdentity(remoteSourceControl: SourceControlURL("https://github.com/Apple/Swift-NIO.git"))),
            #"{"value":"swift-nio"}"#
        )
        XCTAssertEqual(
            try self.json(PackageIdentity(root: try AbsolutePath(validating: "/tmp/MyApp"))),
            #"{"value":"myapp"}"#
        )
        // A plain name keeps its casing.
        XCTAssertEqual(try self.json(PackageIdentity.plain("Foo")), #"{"value":"Foo"}"#)
        // A registry identity is `scope.name`.
        XCTAssertEqual(try self.json(PackageIdentity.plain("mona.LinkedList")), #"{"value":"mona.LinkedList"}"#)
    }

    func testIdentityDecodesFromAString() throws {
        let decoded = try JSONDecoder().decode(Box<PackageIdentity>.self, from: Data(#"{"value":"swift-nio"}"#.utf8))
        XCTAssertEqual(decoded.value, .plain("swift-nio"))
        XCTAssertEqual(decoded.value, PackageIdentity(remoteSourceControl: SourceControlURL("https://github.com/apple/swift-nio.git")))
        // Decoded identities are name-only: they carry no kind.
        XCTAssertNil(decoded.value.kind)
    }

    func testRegistryIdentityRoundTrips() throws {
        let identity = PackageIdentity.plain("mona.LinkedList")
        let decoded = try JSONDecoder().decode(Box<PackageIdentity>.self, from: JSONEncoder().encode(Box(value: identity)))
        XCTAssertEqual(decoded.value, identity)
        XCTAssertEqual(decoded.value.registry?.scope, "mona")
        XCTAssertEqual(decoded.value.registry?.name, "LinkedList")
    }

    // MARK: kind

    func testKindEncodingMatchesPackageReferenceKind() throws {
        let path = try AbsolutePath(validating: "/tmp/pkg")
        let url = SourceControlURL("https://github.com/apple/swift-nio.git")

        XCTAssertEqual(
            try self.jsonEncodable(PackageIdentity.Kind.root(path)),
            try self.jsonEncodable(PackageReference.Kind.root(path))
        )
        XCTAssertEqual(
            try self.jsonEncodable(PackageIdentity.Kind.fileSystem(path)),
            try self.jsonEncodable(PackageReference.Kind.fileSystem(path))
        )
        XCTAssertEqual(
            try self.jsonEncodable(PackageIdentity.Kind.localSourceControl(path)),
            try self.jsonEncodable(PackageReference.Kind.localSourceControl(path))
        )
        XCTAssertEqual(
            try self.jsonEncodable(PackageIdentity.Kind.remoteSourceControl(url)),
            try self.jsonEncodable(PackageReference.Kind.remoteSourceControl(url))
        )
        XCTAssertEqual(
            try self.jsonEncodable(PackageIdentity.Kind.registry),
            try self.jsonEncodable(PackageReference.Kind.registry(.plain("mona.LinkedList")))
        )
    }

    func testKindRoundTrips() throws {
        let path = try AbsolutePath(validating: "/tmp/pkg")
        let url = SourceControlURL("https://github.com/apple/swift-nio.git")
        let kinds: [PackageIdentity.Kind] = [
            .root(path), .fileSystem(path), .localSourceControl(path), .remoteSourceControl(url), .registry,
        ]
        for kind in kinds {
            let decoded = try JSONDecoder().decode(Box<PackageIdentity.Kind>.self, from: JSONEncoder().encode(Box(value: kind)))
            XCTAssertEqual(decoded.value, kind)
        }
    }
}
