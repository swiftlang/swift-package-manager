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

public struct TrustedPublishingConfiguration: Sendable {
    public let audience: String
    public let keySource: OIDCKeySource
    public let publishTokenLifetime: TimeInterval
    public let now: @Sendable () -> Date

    public init(
        audience: String,
        keySource: OIDCKeySource = .discovery,
        publishTokenLifetime: TimeInterval = 15 * 60,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.audience = audience
        self.keySource = keySource
        self.publishTokenLifetime = publishTokenLifetime
        self.now = now
    }

    public static let `default` = TrustedPublishingConfiguration(audience: "https://localhost:8000")
}
