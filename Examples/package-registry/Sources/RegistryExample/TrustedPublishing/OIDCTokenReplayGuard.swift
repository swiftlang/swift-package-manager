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

actor OIDCTokenReplayGuard {
    private var expiryBySignedContent: [TokenHash: Date] = [:]

    func consume(_ token: String, expiresAt: Date, now: Date) -> Bool {
        expiryBySignedContent = expiryBySignedContent.filter { now < $0.value }
        let key = TokenHasher.hash(Self.signedContent(of: token))
        guard expiryBySignedContent[key] == nil else { return false }
        expiryBySignedContent[key] = expiresAt
        return true
    }

    private static func signedContent(of token: String) -> String {
        token.split(separator: ".", omittingEmptySubsequences: false).prefix(2).joined(separator: ".")
    }
}
