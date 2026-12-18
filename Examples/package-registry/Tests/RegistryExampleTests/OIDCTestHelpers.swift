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
import Vapor
@testable import RegistryExample

let oidcNow = Date(timeIntervalSince1970: 1_800_000_000)
let oidcAudience = "https://registry.example.com"

struct TestOIDCToken: JWTPayload {
    var iss: String
    var aud: String
    var sub: String
    var exp: ExpirationClaim
    var nbf: NotBeforeClaim?

    func verify(using algorithm: some JWTAlgorithm) async throws {}
}

struct TestOIDCIssuer: Sendable {
    let url: String
    let key = ES256PrivateKey()
    let kid: JWKIdentifier = "test-key"

    init(url: String = "https://ci.example.com") {
        self.url = url
    }

    var jwks: JWKS {
        let parameters = key.publicKey.parameters!
        return JWKS(keys: [.ecdsa(.es256, identifier: kid, x: parameters.x, y: parameters.y, curve: .p256)])
    }

    var keySource: OIDCKeySource {
        let jwks = self.jwks
        return OIDCKeySource { _, _ in jwks }
    }

    func token(
        subject: String,
        issuer: String? = nil,
        audience: String = oidcAudience,
        expiresAt: Date = oidcNow + 300,
        notBefore: Date? = nil
    ) async throws -> String {
        let keys = JWTKeyCollection()
        await keys.add(ecdsa: key, kid: kid)
        let payload = TestOIDCToken(
            iss: issuer ?? url,
            aud: audience,
            sub: subject,
            exp: ExpirationClaim(value: expiresAt),
            nbf: notBefore.map { NotBeforeClaim(value: $0) }
        )
        return try await keys.sign(payload, kid: kid)
    }
}

func trustedPublishing(keySource: OIDCKeySource) -> TrustedPublishingConfiguration {
    TrustedPublishingConfiguration(audience: oidcAudience, keySource: keySource, now: { oidcNow })
}

struct StubClient: Client {
    let responses: [String: (status: HTTPStatus, body: String)]
    let eventLoop: any EventLoop = MultiThreadedEventLoopGroup.singleton.next()

    func delegating(to eventLoop: any EventLoop) -> any Client {
        self
    }

    func send(_ request: ClientRequest) -> EventLoopFuture<ClientResponse> {
        let response = responses[request.url.string]
            .map { ClientResponse(status: $0.status, body: ByteBuffer(string: $0.body)) }
            ?? ClientResponse(status: .notFound)
        return eventLoop.makeSucceededFuture(response)
    }
}
