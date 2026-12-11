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

public actor PublishTokenStore {
    private var grantsByTokenHash: [TokenHash: PublishGrant] = [:]

    public init() {}

    public func add(_ grant: PublishGrant, for tokenHash: TokenHash) {
        grantsByTokenHash[tokenHash] = grant
    }

    public func grant(for tokenHash: TokenHash, at now: Date) -> PublishGrant? {
        grantsByTokenHash[tokenHash].flatMap { now < $0.expiresAt ? $0 : nil }
    }
}
