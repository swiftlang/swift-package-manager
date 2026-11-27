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

public struct TrustedPublisherRoutes: Sendable {
    let store: TrustedPublisherStore
    let releases: RegistryStore

    public init(store: TrustedPublisherStore, releases: RegistryStore) {
        self.store = store
        self.releases = releases
    }

    public func register(_ router: any RoutesBuilder) {
        router.on(.POST, ":scope", ":name", "oidc", "trusted-publishers", body: .collect(maxSize: "16kb"), use: create)
    }

    @Sendable
    func create(req: Request) async throws -> Response {
        let package = try parseIdentifier(scope: req.parameters.require("scope"), name: req.parameters.require("name"))
        guard await releases.list(package) != nil else {
            throw ProblemDetails.notFound("package not found")
        }
        let body = try decodeBody(req)
        let publisher = try makePublisher(body)
        await store.add(publisher, for: package)
        let payload = TrustedPublisherResponse(id: publisher.id, issuer: publisher.issuer, claims: publisher.claims)
        let response = Response(status: .created, body: .init(data: try JSONEncoder.registry.encode(payload)))
        response.headers.replaceOrAdd(name: .contentType, value: "application/json")
        return response
    }

    private func parseIdentifier(scope: String, name: String) throws -> PackageIdentifier {
        do {
            return try PackageIdentifier(scope: scope, name: name)
        } catch PackageIdentifierError.invalidScope {
            throw ProblemDetails.badRequest("invalid package scope")
        } catch PackageIdentifierError.invalidName {
            throw ProblemDetails.badRequest("invalid package name")
        }
    }

    private func decodeBody(_ req: Request) throws -> CreateTrustedPublisherRequest {
        guard let buffer = req.body.data,
              let body = try? JSONDecoder().decode(CreateTrustedPublisherRequest.self, from: Data(buffer: buffer))
        else {
            throw ProblemDetails.badRequest("invalid request body")
        }
        return body
    }

    private func makePublisher(_ body: CreateTrustedPublisherRequest) throws -> TrustedPublisher {
        do {
            return try TrustedPublisher(issuer: body.issuer, claims: body.claims)
        } catch TrustedPublisherError.invalidIssuer {
            throw ProblemDetails.badRequest("issuer must be an https URL")
        } catch TrustedPublisherError.missingSubject {
            throw ProblemDetails.badRequest("claims must include a non-empty sub")
        }
    }
}

struct CreateTrustedPublisherRequest: Decodable {
    var issuer: String
    var claims: [String: String]
}

struct TrustedPublisherResponse: Encodable {
    var id: UUID
    var issuer: String
    var claims: [String: String]
}
