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
import Foundation
@testable import RegistryExample

@Suite("TrustedPublisherStore")
struct TrustedPublisherStoreTests {
    private func makePublisher(subject: String = "repo:mona/LinkedList:ref:refs/tags/{version}") throws -> TrustedPublisher {
        try TrustedPublisher(issuer: "https://token.actions.githubusercontent.com", claims: ["sub": subject])
    }

    @Test func `a package with no trusted publishers has none`() async throws {
        let store = TrustedPublisherStore()
        let package = try PackageIdentifier(scope: "mona", name: "LinkedList")
        #expect(await store.publishers(for: package).isEmpty)
    }

    @Test func `added publishers are returned in insertion order`() async throws {
        let store = TrustedPublisherStore()
        let package = try PackageIdentifier(scope: "mona", name: "LinkedList")
        let github = try makePublisher()
        let jenkins = try makePublisher(subject: "job:release")
        await store.add(github, for: package)
        await store.add(jenkins, for: package)
        #expect(await store.publishers(for: package) == [github, jenkins])
    }

    @Test func `publishers are bound to their package`() async throws {
        let store = TrustedPublisherStore()
        let linkedList = try PackageIdentifier(scope: "mona", name: "LinkedList")
        let other = try PackageIdentifier(scope: "mona", name: "Other")
        await store.add(try makePublisher(), for: linkedList)
        #expect(await store.publishers(for: other).isEmpty)
    }

    @Test func `package lookup is case insensitive`() async throws {
        let store = TrustedPublisherStore()
        let publisher = try makePublisher()
        await store.add(publisher, for: try PackageIdentifier(scope: "Mona", name: "LinkedList"))
        #expect(await store.publishers(for: try PackageIdentifier(scope: "mona", name: "linkedlist")) == [publisher])
    }
}
