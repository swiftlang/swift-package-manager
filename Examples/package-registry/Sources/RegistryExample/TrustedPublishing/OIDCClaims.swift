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

import JWTKit

struct OIDCClaims: JWTPayload {
    let issuer: IssuerClaim
    let audience: AudienceClaim
    let expiration: ExpirationClaim
    let notBefore: NotBeforeClaim?
    let strings: [String: String]

    private struct ClaimName: CodingKey {
        let stringValue: String
        let intValue: Int? = nil

        init(_ name: String) { self.stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: ClaimName.self)
        self.issuer = try container.decode(IssuerClaim.self, forKey: ClaimName("iss"))
        self.audience = try container.decode(AudienceClaim.self, forKey: ClaimName("aud"))
        self.expiration = try container.decode(ExpirationClaim.self, forKey: ClaimName("exp"))
        self.notBefore = try container.decodeIfPresent(NotBeforeClaim.self, forKey: ClaimName("nbf"))
        self.strings = Dictionary(uniqueKeysWithValues: container.allKeys.compactMap { name in
            (try? container.decode(String.self, forKey: name)).map { (name.stringValue, $0) }
        })
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: ClaimName.self)
        try strings.forEach { name, value in try container.encode(value, forKey: ClaimName(name)) }
        try container.encode(issuer, forKey: ClaimName("iss"))
        try container.encode(audience, forKey: ClaimName("aud"))
        try container.encode(expiration, forKey: ClaimName("exp"))
        try container.encodeIfPresent(notBefore, forKey: ClaimName("nbf"))
    }

    func verify(using algorithm: some JWTAlgorithm) async throws {}
}
