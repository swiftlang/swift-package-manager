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

extension Application {
    private struct TrustedPublisherStoreKey: StorageKey, Sendable {
        typealias Value = TrustedPublisherStore
    }

    public var trustedPublisherStore: TrustedPublisherStore {
        if let existing = storage[TrustedPublisherStoreKey.self] {
            return existing
        }
        let store = TrustedPublisherStore()
        storage[TrustedPublisherStoreKey.self] = store
        return store
    }
}
