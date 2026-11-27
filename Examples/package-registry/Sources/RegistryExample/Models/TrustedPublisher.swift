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

public enum TrustedPublisherError: Error, Equatable, Sendable {
    case invalidIssuer
    case missingSubject
}

public struct TrustedPublisher: Sendable, Equatable {
    public let id: UUID
    public let issuer: String
    public let claims: [String: String]

    public init(issuer: String, claims: [String: String]) throws {
        guard Self.isHTTPSURL(issuer) else {
            throw TrustedPublisherError.invalidIssuer
        }
        guard claims["sub"]?.isEmpty == false else {
            throw TrustedPublisherError.missingSubject
        }
        self.id = UUID()
        self.issuer = issuer
        self.claims = claims
    }

    // Checks if the given claims match this publisher's claims
    // Claims are often specific to a version, so this check substitutes {version} with the semver that is being published
    public func authorizes(issuer: String, claims tokenClaims: [String: String], version: PackageVersion) -> Bool {
        issuer == self.issuer && claims.allSatisfy { name, expected in
            tokenClaims[name] == expected.replacingOccurrences(of: "{version}", with: version.description)
        }
    }

    private static func isHTTPSURL(_ string: String) -> Bool {
        guard let url = URL(string: string) else { return false }
        return url.scheme == "https" && url.host?.isEmpty == false
    }
}
