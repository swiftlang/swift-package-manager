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

@Suite("PublishTokenStore")
struct PublishTokenStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeGrant(expiresAt: Date) throws -> PublishGrant {
        PublishGrant(
            package: try PackageIdentifier(scope: "mona", name: "LinkedList"),
            version: try PackageVersion("1.0.0"),
            expiresAt: expiresAt
        )
    }

    @Test func `an unexpired grant is returned for its token`() async throws {
        let store = PublishTokenStore()
        let grant = try makeGrant(expiresAt: now + 60)
        await store.add(grant, for: TokenHasher.hash("publish-token"))
        #expect(await store.grant(for: TokenHasher.hash("publish-token"), at: now) == grant)
    }

    @Test func `an unknown token has no grant`() async throws {
        let store = PublishTokenStore()
        await store.add(try makeGrant(expiresAt: now + 60), for: TokenHasher.hash("publish-token"))
        #expect(await store.grant(for: TokenHasher.hash("other"), at: now) == nil)
    }

    @Test func `an expired grant is not returned`() async throws {
        let store = PublishTokenStore()
        await store.add(try makeGrant(expiresAt: now + 60), for: TokenHasher.hash("publish-token"))
        #expect(await store.grant(for: TokenHasher.hash("publish-token"), at: now + 60) == nil)
    }
}
