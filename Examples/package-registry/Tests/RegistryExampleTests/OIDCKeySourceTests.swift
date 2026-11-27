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
@testable import RegistryExample

@Suite("OIDC discovery")
struct OIDCKeySourceTests {
    private let issuer = TestOIDCIssuer()
    private let configurationURL = "https://ci.example.com/.well-known/openid-configuration"
    private let jwksURL = "https://ci.example.com/keys"

    private func jwksJSON() throws -> String {
        String(decoding: try JSONEncoder().encode(issuer.jwks), as: UTF8.self)
    }

    private func document(issuer: String = "https://ci.example.com", jwksURI: String? = nil) -> String {
        #"{"issuer":"\#(issuer)","jwks_uri":"\#(jwksURI ?? jwksURL)"}"#
    }

    @Test func `keys are resolved through the discovery document`() async throws {
        let client = StubClient(responses: [
            configurationURL: (.ok, document()),
            jwksURL: (.ok, try jwksJSON()),
        ])
        let jwks = try await OIDCKeySource.discovery.jwks(issuer: issuer.url, client: client)
        #expect(jwks == issuer.jwks)
    }

    @Test func `a document for another issuer is rejected`() async throws {
        let client = StubClient(responses: [
            configurationURL: (.ok, document(issuer: "https://evil.example.com")),
            jwksURL: (.ok, try jwksJSON()),
        ])
        await #expect(throws: OIDCDiscoveryError.issuerMismatch) {
            try await OIDCKeySource.discovery.jwks(issuer: issuer.url, client: client)
        }
    }

    @Test func `a jwks_uri that is not https is rejected`() async throws {
        let client = StubClient(responses: [
            configurationURL: (.ok, document(jwksURI: "http://ci.example.com/keys")),
            "http://ci.example.com/keys": (.ok, try jwksJSON()),
        ])
        await #expect(throws: OIDCDiscoveryError.insecureJWKSURI) {
            try await OIDCKeySource.discovery.jwks(issuer: issuer.url, client: client)
        }
    }

    @Test func `a failed fetch is rejected`() async throws {
        let client = StubClient(responses: [configurationURL: (.ok, document())])
        await #expect(throws: OIDCDiscoveryError.requestFailed(jwksURL, 404)) {
            try await OIDCKeySource.discovery.jwks(issuer: issuer.url, client: client)
        }
    }
}
