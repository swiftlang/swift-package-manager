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
@testable import RegistryExample

@Suite("POST /{scope}/{name}/{version}/oidc/publish-token")
struct PublishTokenRouteTests {
    private let issuer = TestOIDCIssuer()
    private let path = "/mona/LinkedList/1.0.0/oidc/publish-token"
    private let releaseSubject = "repo:mona/LinkedList:ref:refs/tags/1.0.0"

    private struct DecodedPublishToken: Decodable {
        let publishToken: String
    }

    private actor KeyFetches {
        private(set) var issuers: [String] = []
        func record(_ issuer: String) { issuers.append(issuer) }
    }

    private func withTrustedApp(
        keySource: OIDCKeySource? = nil,
        _ test: (Application) async throws -> Void
    ) async throws {
        try await withRegistryApp(
            authEnabled: true,
            trustedPublishing: trustedPublishing(keySource: keySource ?? issuer.keySource)
        ) { app in
            await app.trustedPublisherStore.add(
                try TrustedPublisher(issuer: issuer.url, claims: ["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"]),
                for: try PackageIdentifier(scope: "mona", name: "LinkedList")
            )
            try await test(app)
        }
    }

    private func expectProblem(
        _ app: Application,
        token: String,
        path: String? = nil,
        status: HTTPStatus,
        detail: String
    ) async throws {
        try await app.testing().test(.POST, path ?? self.path, headers: bearerHeaders(token)) { res async in
            #expect(res.status == status)
            #expect(res.headers.first(name: .contentType) == "application/problem+json")
            #expect(res.body.string.contains(detail))
        }
    }

    @Test func `a matching OIDC token is exchanged for a publish token`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            var body = ""
            try await app.testing().test(.POST, path, headers: bearerHeaders(token)) { res async in
                #expect(res.status == .created)
                #expect(res.headers.first(name: .contentType) == "application/json")
                body = res.body.string
            }
            let decoded = try JSONDecoder().decode(DecodedPublishToken.self, from: Data(body.utf8))
            #expect(!decoded.publishToken.isEmpty)
        }
    }

    @Test func `the publish token grants publishing this version for fifteen minutes`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            var body = ""
            try await app.testing().test(.POST, path, headers: bearerHeaders(token)) { res async in
                body = res.body.string
            }
            let decoded = try JSONDecoder().decode(DecodedPublishToken.self, from: Data(body.utf8))
            let grant = await app.publishTokenStore.grant(for: TokenHasher.hash(decoded.publishToken), at: oidcNow)
            #expect(grant == PublishGrant(
                package: try PackageIdentifier(scope: "mona", name: "LinkedList"),
                version: try PackageVersion("1.0.0"),
                expiresAt: oidcNow + 15 * 60
            ))
        }
    }

    @Test func `the exchange does not need registry credentials`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            try await app.testing().test(.POST, path, headers: bearerHeaders(token)) { res async in
                #expect(res.status == .created)
            }
        }
    }

    @Test func `a token for another version is forbidden`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            try await expectProblem(
                app, token: token, path: "/mona/LinkedList/2.0.0/oidc/publish-token",
                status: .forbidden, detail: "OIDC token claims do not match a trusted publisher"
            )
        }
    }

    @Test func `a package without trusted publishers is 404`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: "repo:mona/Other:ref:refs/tags/1.0.0")
            try await expectProblem(
                app, token: token, path: "/mona/Other/1.0.0/oidc/publish-token",
                status: .notFound, detail: "no trusted publishers for mona.Other"
            )
        }
    }

    @Test func `a missing OIDC token is 401`() async throws {
        try await withTrustedApp { app in
            try await app.testing().test(.POST, path) { res async in
                #expect(res.status == .unauthorized)
                #expect(res.body.string.contains("missing OIDC token"))
            }
        }
    }

    @Test func `a malformed OIDC token is 401`() async throws {
        try await withTrustedApp { app in
            try await expectProblem(app, token: "not-a-jwt", status: .unauthorized, detail: "malformed OIDC token")
        }
    }

    @Test func `an issuer without a trusted publisher is 401 and fetches no keys`() async throws {
        let fetches = KeyFetches()
        let keySource = OIDCKeySource { issuerURL, _ in
            await fetches.record(issuerURL)
            return issuer.jwks
        }
        try await withTrustedApp(keySource: keySource) { app in
            let token = try await issuer.token(subject: releaseSubject, issuer: "https://evil.example.com")
            try await expectProblem(
                app, token: token, status: .unauthorized,
                detail: "no trusted publisher for issuer https://evil.example.com"
            )
        }
        #expect(await fetches.issuers.isEmpty)
    }

    @Test func `a token signed by another key is 401`() async throws {
        try await withTrustedApp { app in
            let impostor = TestOIDCIssuer(url: issuer.url)
            let token = try await impostor.token(subject: releaseSubject)
            try await expectProblem(app, token: token, status: .unauthorized, detail: "OIDC token signature is invalid")
        }
    }

    @Test func `a token for another audience is 401`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject, audience: "https://other-registry.example.com")
            try await expectProblem(
                app, token: token, status: .unauthorized, detail: "OIDC token audience must include \(oidcAudience)"
            )
        }
    }

    @Test func `an expired token is 401`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject, expiresAt: oidcNow)
            try await expectProblem(app, token: token, status: .unauthorized, detail: "OIDC token expired")
        }
    }

    @Test func `a token that is not yet valid is 401`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject, notBefore: oidcNow + 60)
            try await expectProblem(app, token: token, status: .unauthorized, detail: "OIDC token is not yet valid")
        }
    }

    @Test func `claims that match no trusted publisher are forbidden`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: "repo:mona/LinkedList:ref:refs/heads/main")
            try await expectProblem(
                app, token: token, status: .forbidden, detail: "OIDC token claims do not match a trusted publisher"
            )
        }
    }

    @Test func `an OIDC token can only be exchanged once`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            try await app.testing().test(.POST, path, headers: bearerHeaders(token)) { res async in
                #expect(res.status == .created)
            }
            try await expectProblem(app, token: token, status: .unauthorized, detail: "OIDC token was already used")
        }
    }

    @Test func `unreachable issuer keys are 502`() async throws {
        let keySource = OIDCKeySource { _, _ in throw OIDCDiscoveryError.requestFailed("https://ci.example.com", 500) }
        try await withTrustedApp(keySource: keySource) { app in
            let token = try await issuer.token(subject: releaseSubject)
            try await expectProblem(
                app, token: token, status: .badGateway,
                detail: "could not fetch signing keys for https://ci.example.com"
            )
        }
    }

    @Test func `an invalid version is 400`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            try await expectProblem(
                app, token: token, path: "/mona/LinkedList/not-a-version/oidc/publish-token",
                status: .badRequest, detail: "invalid version"
            )
        }
    }

    @Test func `an invalid package name is 400`() async throws {
        try await withTrustedApp { app in
            let token = try await issuer.token(subject: releaseSubject)
            try await expectProblem(
                app, token: token, path: "/mona/-LinkedList/1.0.0/oidc/publish-token",
                status: .badRequest, detail: "invalid package name"
            )
        }
    }
}
