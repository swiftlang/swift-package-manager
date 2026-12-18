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

@Suite("OIDCTokenReplayGuard")
struct OIDCTokenReplayGuardTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func `a token can be consumed once`() async {
        let guard_ = OIDCTokenReplayGuard()
        #expect(await guard_.consume("header.payload.signature", expiresAt: now + 60, now: now))
        #expect(await !guard_.consume("header.payload.signature", expiresAt: now + 60, now: now))
    }

    @Test func `a re-signed token with the same signed content is a replay`() async {
        let guard_ = OIDCTokenReplayGuard()
        #expect(await guard_.consume("header.payload.signature", expiresAt: now + 60, now: now))
        #expect(await !guard_.consume("header.payload.malleated", expiresAt: now + 60, now: now))
    }

    @Test func `different tokens are independent`() async {
        let guard_ = OIDCTokenReplayGuard()
        #expect(await guard_.consume("header.first.signature", expiresAt: now + 60, now: now))
        #expect(await guard_.consume("header.second.signature", expiresAt: now + 60, now: now))
    }

    @Test func `consumed tokens are forgotten once they expire`() async {
        let guard_ = OIDCTokenReplayGuard()
        #expect(await guard_.consume("header.payload.signature", expiresAt: now + 60, now: now))
        #expect(await guard_.consume("header.payload.signature", expiresAt: now + 120, now: now + 60))
    }
}
