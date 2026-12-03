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

public struct PublishGrant: Sendable, Equatable {
    public let package: PackageIdentifier
    public let version: PackageVersion
    public let expiresAt: Date

    public init(package: PackageIdentifier, version: PackageVersion, expiresAt: Date) {
        self.package = package
        self.version = version
        self.expiresAt = expiresAt
    }
}
