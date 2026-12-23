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

public actor TrustedPublisherStore {
    private var publishersByPackage: [PackageIdentifier: [TrustedPublisher]] = [:]

    public init() {}

    public func add(_ publisher: TrustedPublisher, for package: PackageIdentifier) {
        publishersByPackage[package, default: []].append(publisher)
    }

    public func publishers(for package: PackageIdentifier) -> [TrustedPublisher] {
        publishersByPackage[package] ?? []
    }
}
