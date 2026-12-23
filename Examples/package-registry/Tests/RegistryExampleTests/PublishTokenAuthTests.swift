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
import Vapor
import VaporTesting
@testable import RegistryExample

@Suite("Publishing with a publish token")
struct PublishTokenAuthTests {
    private let issuer = TestOIDCIssuer()

    private func withGrant(
        version: String = "1.0.0",
        expiresAt: Date = oidcNow + 60,
        _ test: (Application) async throws -> Void
    ) async throws {
        try await withRegistryApp(authEnabled: true, trustedPublishing: trustedPublishing(keySource: issuer.keySource)) { app in
            await app.publishTokenStore.add(
                PublishGrant(
                    package: try PackageIdentifier(scope: "mona", name: "LinkedList"),
                    version: try PackageVersion(version),
                    expiresAt: expiresAt
                ),
                for: TokenHasher.hash("publish-token")
            )
            try await test(app)
        }
    }

    private func publish(_ app: Application, path: String, token: String) async throws -> TestingHTTPResponse {
        var headers = publishHeaders()
        headers.replaceOrAdd(name: .authorization, value: "Bearer \(token)")
        var captured: TestingHTTPResponse?
        try await app.testing().test(
            .PUT, path, headers: headers,
            body: publishMultipartBody(zip: try makeHelloWorldZip(), metadata: nil)
        ) { res async in
            captured = res
        }
        return try #require(captured)
    }

    @Test func `a publish token authorizes publishing its package and version`() async throws {
        try await withGrant { app in
            let res = try await publish(app, path: "/mona/LinkedList/1.0.0", token: "publish-token")
            #expect(res.status == .created)
        }
    }

    @Test func `a publish token for another version is forbidden`() async throws {
        try await withGrant { app in
            let res = try await publish(app, path: "/mona/LinkedList/2.0.0", token: "publish-token")
            #expect(res.status == .forbidden)
            #expect(res.headers.first(name: .contentType) == "application/problem+json")
            #expect(res.body.string.contains("publish token does not grant mona.LinkedList 2.0.0"))
        }
    }

    @Test func `a publish token for another package is forbidden`() async throws {
        try await withGrant { app in
            let res = try await publish(app, path: "/mona/Other/1.0.0", token: "publish-token")
            #expect(res.status == .forbidden)
        }
    }

    @Test func `a publish token only matches its exact version string`() async throws {
        try await withGrant { app in
            let res = try await publish(app, path: "/mona/LinkedList/1.0.0+build", token: "publish-token")
            #expect(res.status == .forbidden)
        }
    }

    @Test func `an expired publish token is 401`() async throws {
        try await withGrant(expiresAt: oidcNow) { app in
            let res = try await publish(app, path: "/mona/LinkedList/1.0.0", token: "publish-token")
            #expect(res.status == .unauthorized)
            #expect(res.headers.first(name: .wwwAuthenticate) == "Basic, Bearer")
        }
    }

    @Test func `an unknown bearer token is 401`() async throws {
        try await withGrant { app in
            let res = try await publish(app, path: "/mona/LinkedList/1.0.0", token: "not-a-publish-token")
            #expect(res.status == .unauthorized)
        }
    }

    @Test func `a publish token cannot create trusted publishers`() async throws {
        try await withGrant { app in
            let body = #"{"issuer":"https://ci.example.com","claims":{"sub":"job:release"}}"#
            try await app.testing().test(
                .POST, "/mona/LinkedList/oidc/trusted-publishers",
                headers: bearerHeaders("publish-token"), body: jsonBody(body)
            ) { res async in
                #expect(res.status == .unauthorized)
            }
            #expect(await app.trustedPublisherStore.publishers(for: try PackageIdentifier(scope: "mona", name: "LinkedList")).isEmpty)
        }
    }

    @Test func `an exchanged OIDC token publishes end to end`() async throws {
        try await withRegistryApp(authEnabled: true, trustedPublishing: trustedPublishing(keySource: issuer.keySource)) { app in
            await app.trustedPublisherStore.add(
                try TrustedPublisher(issuer: issuer.url, claims: ["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"]),
                for: try PackageIdentifier(scope: "mona", name: "LinkedList")
            )
            let oidcToken = try await issuer.token(subject: "repo:mona/LinkedList:ref:refs/tags/1.0.0")
            var body = ""
            try await app.testing().test(
                .POST, "/mona/LinkedList/1.0.0/oidc/publish-token", headers: bearerHeaders(oidcToken)
            ) { res async in
                #expect(res.status == .created)
                body = res.body.string
            }
            let publishToken = try JSONDecoder().decode([String: String].self, from: Data(body.utf8))["publishToken"]
            let res = try await publish(app, path: "/mona/LinkedList/1.0.0", token: try #require(publishToken))
            #expect(res.status == .created)
        }
    }
}
