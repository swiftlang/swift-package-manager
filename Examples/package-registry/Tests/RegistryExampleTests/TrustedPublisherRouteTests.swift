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

@Suite("POST /{scope}/{name}/oidc/trusted-publishers")
struct TrustedPublisherRouteTests {
    private let path = "/mona/LinkedList/oidc/trusted-publishers"
    private let validBody = #"{"issuer":"https://token.actions.githubusercontent.com","claims":{"sub":"repo:mona/LinkedList:ref:refs/tags/{version}"}}"#

    private struct DecodedPublisher: Decodable {
        let id: UUID
        let issuer: String
        let claims: [String: String]
    }

    private func withSignedInApp(_ test: (Application, HTTPHeaders) async throws -> Void) async throws {
        try await withRegistryApp(authEnabled: true) { app in
            _ = try await UserRegistrar(store: app.userStore, tokenGenerator: TokenGenerator { "the-token" })
                .register(email: "mona@example.com", password: nil)
            try await test(app, bearerHeaders("the-token"))
        }
    }

    private func withPublishedPackage(_ test: (Application, HTTPHeaders) async throws -> Void) async throws {
        try await withSignedInApp { app, headers in
            var publishHeaders = publishHeaders()
            publishHeaders.replaceOrAdd(name: .authorization, value: "Bearer the-token")
            try await app.testing().test(
                .PUT, "/mona/LinkedList/1.0.0",
                headers: publishHeaders,
                body: publishMultipartBody(zip: try makeHelloWorldZip(), metadata: nil)
            ) { res async in
                #expect(res.status == .created)
            }
            try await test(app, headers)
        }
    }

    @Test func `creating a trusted publisher returns 201 with its id, issuer, and claims`() async throws {
        try await withPublishedPackage { app, headers in
            var body = ""
            try await app.testing().test(.POST, path, headers: headers, body: jsonBody(validBody)) { res async in
                #expect(res.status == .created)
                #expect(res.headers.first(name: .contentType) == "application/json")
                body = res.body.string
            }
            let decoded = try JSONDecoder().decode(DecodedPublisher.self, from: Data(body.utf8))
            #expect(decoded.issuer == "https://token.actions.githubusercontent.com")
            #expect(decoded.claims == ["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"])
        }
    }

    @Test func `the created publisher is stored under the package`() async throws {
        try await withPublishedPackage { app, headers in
            var body = ""
            try await app.testing().test(.POST, path, headers: headers, body: jsonBody(validBody)) { res async in
                body = res.body.string
            }
            let decoded = try JSONDecoder().decode(DecodedPublisher.self, from: Data(body.utf8))
            let stored = await app.trustedPublisherStore.publishers(for: try PackageIdentifier(scope: "mona", name: "LinkedList"))
            #expect(stored.map(\.id) == [decoded.id])
        }
    }

    @Test func `a package with no releases is 404`() async throws {
        try await withSignedInApp { app, headers in
            try await app.testing().test(.POST, path, headers: headers, body: jsonBody(validBody)) { res async in
                #expect(res.status == .notFound)
                #expect(res.headers.first(name: .contentType) == "application/problem+json")
                #expect(res.body.string.contains("package not found"))
            }
            #expect(await app.trustedPublisherStore.publishers(for: try PackageIdentifier(scope: "mona", name: "LinkedList")).isEmpty)
        }
    }

    @Test func `creating a trusted publisher without credentials is 401`() async throws {
        try await withRegistryApp(authEnabled: true) { app in
            try await app.testing().test(.POST, path, body: jsonBody(validBody)) { res async in
                #expect(res.status == .unauthorized)
            }
            #expect(await app.trustedPublisherStore.publishers(for: try PackageIdentifier(scope: "mona", name: "LinkedList")).isEmpty)
        }
    }

    @Test func `an issuer that is not https is 400`() async throws {
        try await withPublishedPackage { app, headers in
            let body = #"{"issuer":"http://ci.example.com","claims":{"sub":"job:release"}}"#
            try await app.testing().test(.POST, path, headers: headers, body: jsonBody(body)) { res async in
                #expect(res.status == .badRequest)
                #expect(res.headers.first(name: .contentType) == "application/problem+json")
                #expect(res.body.string.contains("issuer must be an https URL"))
            }
        }
    }

    @Test func `claims without a subject are 400`() async throws {
        try await withPublishedPackage { app, headers in
            let body = #"{"issuer":"https://ci.example.com","claims":{"repository":"mona/LinkedList"}}"#
            try await app.testing().test(.POST, path, headers: headers, body: jsonBody(body)) { res async in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("claims must include a non-empty sub"))
            }
        }
    }

    @Test func `an invalid package scope is 400`() async throws {
        try await withSignedInApp { app, headers in
            try await app.testing().test(
                .POST, "/-mona/LinkedList/oidc/trusted-publishers", headers: headers, body: jsonBody(validBody)
            ) { res async in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("invalid package scope"))
            }
        }
    }

    @Test func `a malformed body is 400`() async throws {
        try await withPublishedPackage { app, headers in
            try await app.testing().test(.POST, path, headers: headers, body: jsonBody(#"{"issuer": "#)) { res async in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("invalid request body"))
            }
        }
    }
}
