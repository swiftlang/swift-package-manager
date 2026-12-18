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
import Vapor

public func configure(
    _ app: Application,
    provider: IdentityProvider,
    now: @escaping @Sendable () -> Date = { Date() }
) async throws {
    ProviderRoutes(provider: provider, now: now).register(app)
}

struct ProviderRoutes: Sendable {
    let provider: IdentityProvider
    let now: @Sendable () -> Date

    func register(_ router: any RoutesBuilder) {
        router.get(".well-known", "openid-configuration", use: discovery)
        router.get(".well-known", "jwks.json", use: keys)
        router.post("token", use: token)
    }

    @Sendable
    func discovery(req: Request) async throws -> Response {
        try json(DiscoveryDocument(
            issuer: provider.issuer,
            jwks_uri: provider.jwksURI,
            id_token_signing_alg_values_supported: ["ES256"]
        ))
    }

    @Sendable
    func keys(req: Request) async throws -> Response {
        try json(provider.jwks)
    }

    @Sendable
    func token(req: Request) async throws -> Response {
        let request = try decode(req)
        do {
            return try json(MintedToken(token: try await provider.mint(request, now: now())))
        } catch TokenRequestError.reservedClaim(let name) {
            throw Abort(.badRequest, reason: "claim \(name) is reserved")
        } catch TokenRequestError.nonPositiveLifetime {
            throw Abort(.badRequest, reason: "expiresIn must be positive")
        }
    }

    private func decode(_ req: Request) throws -> TokenRequest {
        guard let buffer = req.body.data,
              let request = try? JSONDecoder().decode(TokenRequest.self, from: Data(buffer: buffer))
        else {
            throw Abort(.badRequest, reason: "expected a JSON body with aud and sub")
        }
        return request
    }

    private func json(_ value: some Encodable) throws -> Response {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let response = Response(status: .ok, body: .init(data: try encoder.encode(value)))
        response.headers.contentType = .json
        return response
    }
}

private struct DiscoveryDocument: Encodable {
    let issuer: String
    let jwks_uri: String
    let id_token_signing_alg_values_supported: [String]
}

private struct MintedToken: Encodable {
    let token: String
}
