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

public enum TokenRequestError: Error, Equatable, Sendable {
    case reservedClaim(String)
    case nonPositiveLifetime
}

public struct IdentityProvider: Sendable {
    public let issuer: String
    let key: ES256PrivateKey
    let keyID: JWKIdentifier

    public init(issuer: String, key: ES256PrivateKey = ES256PrivateKey(), keyID: String = UUID().uuidString) {
        self.issuer = issuer
        self.key = key
        self.keyID = JWKIdentifier(string: keyID)
    }

    public var jwksURI: String {
        "\(issuer)/.well-known/jwks.json"
    }

    public var jwks: JWKS {
        let keys = key.publicKey.parameters.map { parameters in
            [JWK.ecdsa(.es256, identifier: keyID, x: parameters.x, y: parameters.y, curve: .p256)]
        }
        return JWKS(keys: keys ?? [])
    }

    func mint(_ request: TokenRequest, now: Date) async throws -> String {
        if let reserved = request.claims?.keys.first(where: IdentityToken.registeredClaims.contains) {
            throw TokenRequestError.reservedClaim(reserved)
        }
        let lifetime = request.expiresIn ?? 300
        guard lifetime > 0 else {
            throw TokenRequestError.nonPositiveLifetime
        }
        let token = IdentityToken(
            issuer: issuer,
            audience: request.aud,
            subject: request.sub,
            issuedAt: now,
            expiresAt: now + TimeInterval(lifetime),
            id: UUID().uuidString,
            claims: request.claims ?? [:]
        )
        let keys = JWTKeyCollection()
        await keys.add(ecdsa: key, kid: keyID)
        return try await keys.sign(token, kid: keyID)
    }
}

struct TokenRequest: Decodable {
    let aud: String
    let sub: String
    let claims: [String: String]?
    let expiresIn: Int?
}
