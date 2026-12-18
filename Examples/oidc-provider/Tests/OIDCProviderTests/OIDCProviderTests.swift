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

import Testing
import Foundation
import JWTKit
import Vapor
import VaporTesting
@testable import OIDCProvider

@Suite("OIDC provider")
struct OIDCProviderTests {
    private let issuer = "https://localhost:8001"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Discovery: Decodable {
        let issuer: String
        let jwks_uri: String
        let id_token_signing_alg_values_supported: [String]
    }

    private struct MintedToken: Decodable {
        let token: String
    }

    private struct Claims: JWTPayload {
        let iss: String
        let aud: String
        let sub: String
        let iat: Date
        let nbf: Date
        let exp: Date
        let jti: String
        let repository: String?

        func verify(using algorithm: some JWTAlgorithm) async throws {}
    }

    private func withProvider(_ test: (Application) async throws -> Void) async throws {
        let app = try await Application.make(.testing)
        app.logger.logLevel = .warning
        do {
            try await configure(app, provider: IdentityProvider(issuer: issuer), now: { now })
            try await app.asyncBoot()
            try await test(app)
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, from app: Application) async throws -> T {
        var body = ""
        try await app.testing().test(.GET, path) { res async in
            #expect(res.status == .ok)
            body = res.body.string
        }
        return try JSONDecoder().decode(T.self, from: Data(body.utf8))
    }

    private func mint(_ request: String, from app: Application) async throws -> String {
        var body = ""
        try await app.testing().test(.POST, "/token", body: ByteBuffer(string: request)) { res async in
            #expect(res.status == .ok)
            body = res.body.string
        }
        return try JSONDecoder().decode(MintedToken.self, from: Data(body.utf8)).token
    }

    private func verify(_ token: String, from app: Application) async throws -> Claims {
        let jwks = try await get(JWKS.self, "/.well-known/jwks.json", from: app)
        let keys = try await JWTKeyCollection().add(jwks: jwks)
        return try await keys.verify(token, as: Claims.self)
    }

    @Test func `the discovery document names the issuer and its keys`() async throws {
        try await withProvider { app in
            let discovery = try await get(Discovery.self, "/.well-known/openid-configuration", from: app)
            #expect(discovery.issuer == issuer)
            #expect(discovery.jwks_uri == "\(issuer)/.well-known/jwks.json")
            #expect(discovery.id_token_signing_alg_values_supported == ["ES256"])
        }
    }

    @Test func `a minted token verifies against the published keys`() async throws {
        try await withProvider { app in
            let token = try await mint(#"{"aud":"https://localhost:8000","sub":"repo:mona/HelloWorld:ref:refs/tags/1.0.0"}"#, from: app)
            let claims = try await verify(token, from: app)
            #expect(claims.iss == issuer)
            #expect(claims.aud == "https://localhost:8000")
            #expect(claims.sub == "repo:mona/HelloWorld:ref:refs/tags/1.0.0")
        }
    }

    @Test func `a minted token is valid for five minutes by default`() async throws {
        try await withProvider { app in
            let claims = try await verify(try await mint(#"{"aud":"a","sub":"s"}"#, from: app), from: app)
            #expect(claims.iat == now)
            #expect(claims.nbf == now)
            #expect(claims.exp == now + 300)
        }
    }

    @Test func `the lifetime can be chosen`() async throws {
        try await withProvider { app in
            let claims = try await verify(try await mint(#"{"aud":"a","sub":"s","expiresIn":60}"#, from: app), from: app)
            #expect(claims.exp == now + 60)
        }
    }

    @Test func `extra claims are included`() async throws {
        try await withProvider { app in
            let token = try await mint(#"{"aud":"a","sub":"s","claims":{"repository":"mona/HelloWorld"}}"#, from: app)
            #expect(try await verify(token, from: app).repository == "mona/HelloWorld")
        }
    }

    @Test func `each token gets its own id`() async throws {
        try await withProvider { app in
            let first = try await verify(try await mint(#"{"aud":"a","sub":"s"}"#, from: app), from: app)
            let second = try await verify(try await mint(#"{"aud":"a","sub":"s"}"#, from: app), from: app)
            #expect(first.jti != second.jti)
        }
    }

    @Test(arguments: ["iss", "aud", "sub", "iat", "nbf", "exp", "jti"])
    func `extra claims cannot override registered claims`(name: String) async throws {
        try await withProvider { app in
            try await app.testing().test(
                .POST, "/token", body: ByteBuffer(string: #"{"aud":"a","sub":"s","claims":{"\#(name)":"x"}}"#)
            ) { res async in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("claim \(name) is reserved"))
            }
        }
    }

    @Test(arguments: [0, -1])
    func `a lifetime that is not positive is rejected`(expiresIn: Int) async throws {
        try await withProvider { app in
            try await app.testing().test(
                .POST, "/token", body: ByteBuffer(string: #"{"aud":"a","sub":"s","expiresIn":\#(expiresIn)}"#)
            ) { res async in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("expiresIn must be positive"))
            }
        }
    }

    @Test func `a request without an audience is rejected`() async throws {
        try await withProvider { app in
            try await app.testing().test(.POST, "/token", body: ByteBuffer(string: #"{"sub":"s"}"#)) { res async in
                #expect(res.status == .badRequest)
            }
        }
    }
}
