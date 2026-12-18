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
import JWTKit

struct IdentityToken: JWTPayload {
    static let registeredClaims: Set<String> = ["iss", "aud", "sub", "iat", "nbf", "exp", "jti"]

    let issuer: String
    let audience: String
    let subject: String
    let issuedAt: Date
    let expiresAt: Date
    let id: String
    let claims: [String: String]

    init(issuer: String, audience: String, subject: String, issuedAt: Date, expiresAt: Date, id: String, claims: [String: String]) {
        self.issuer = issuer
        self.audience = audience
        self.subject = subject
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.id = id
        self.claims = claims
    }

    private struct ClaimName: CodingKey {
        let stringValue: String
        let intValue: Int? = nil

        init(_ name: String) { self.stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: ClaimName.self)
        self.issuer = try container.decode(String.self, forKey: ClaimName("iss"))
        self.audience = try container.decode(String.self, forKey: ClaimName("aud"))
        self.subject = try container.decode(String.self, forKey: ClaimName("sub"))
        self.issuedAt = try container.decode(Date.self, forKey: ClaimName("iat"))
        self.expiresAt = try container.decode(Date.self, forKey: ClaimName("exp"))
        self.id = try container.decode(String.self, forKey: ClaimName("jti"))
        self.claims = Dictionary(uniqueKeysWithValues: container.allKeys
            .filter { !Self.registeredClaims.contains($0.stringValue) }
            .compactMap { name in (try? container.decode(String.self, forKey: name)).map { (name.stringValue, $0) } })
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: ClaimName.self)
        try claims.forEach { name, value in try container.encode(value, forKey: ClaimName(name)) }
        try container.encode(issuer, forKey: ClaimName("iss"))
        try container.encode(audience, forKey: ClaimName("aud"))
        try container.encode(subject, forKey: ClaimName("sub"))
        try container.encode(issuedAt, forKey: ClaimName("iat"))
        try container.encode(issuedAt, forKey: ClaimName("nbf"))
        try container.encode(expiresAt, forKey: ClaimName("exp"))
        try container.encode(id, forKey: ClaimName("jti"))
    }

    func verify(using algorithm: some JWTAlgorithm) async throws {}
}
