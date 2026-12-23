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
    private struct PublishTokenStoreKey: StorageKey, Sendable {
        typealias Value = PublishTokenStore
    }

    public var publishTokenStore: PublishTokenStore {
        if let existing = storage[PublishTokenStoreKey.self] {
            return existing
        }
        let store = PublishTokenStore()
        storage[PublishTokenStoreKey.self] = store
        return store
    }
}
