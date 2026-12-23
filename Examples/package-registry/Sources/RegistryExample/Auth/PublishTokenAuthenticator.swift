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

import Vapor

extension PublishGrant: Authenticatable {}

public struct PublishTokenAuthenticator: AsyncBearerAuthenticator {
    let store: PublishTokenStore
    let now: @Sendable () -> Date

    public init(store: PublishTokenStore, now: @escaping @Sendable () -> Date) {
        self.store = store
        self.now = now
    }

    public func authenticate(bearer: BearerAuthorization, for request: Request) async throws {
        guard let grant = await store.grant(for: TokenHasher.hash(bearer.token), at: now()) else { return }
        request.auth.login(grant)
    }
}
