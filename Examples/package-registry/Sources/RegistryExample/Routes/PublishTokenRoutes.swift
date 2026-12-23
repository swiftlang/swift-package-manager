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

public struct PublishTokenRoutes: Sendable {
    let exchange: PublishTokenExchange

    public init(exchange: PublishTokenExchange) {
        self.exchange = exchange
    }

    public func register(_ router: any RoutesBuilder) {
        router.post(":scope", ":name", ":version", "oidc", "publish-token", use: create)
    }

    @Sendable
    func create(req: Request) async throws -> Response {
        let package = try req.packageIdentifier()
        let version = try req.packageVersion()
        guard let oidcToken = req.headers.bearerAuthorization?.token else {
            throw ProblemDetails.unauthorized("missing OIDC token")
        }
        let publishToken: String
        do {
            publishToken = try await exchange.exchange(
                oidcToken: oidcToken, package: package, version: version, client: req.client)
        } catch let error as PublishTokenExchangeError {
            throw problemDetails(for: error, package: package)
        }
        let data = try JSONEncoder.registry.encode(PublishTokenResponse(publishToken: publishToken))
        let response = Response(status: .created, body: .init(data: data))
        response.headers.replaceOrAdd(name: .contentType, value: "application/json")
        return response
    }

    private func problemDetails(for error: PublishTokenExchangeError, package: PackageIdentifier) -> ProblemDetails {
        switch error {
        case .noTrustedPublishers:
            return .notFound("no trusted publishers for \(package)")
        case .malformedToken:
            return .unauthorized("malformed OIDC token")
        case .untrustedIssuer(let issuer):
            return .unauthorized("no trusted publisher for issuer \(issuer)")
        case .keysUnavailable(let issuer):
            return ProblemDetails(status: .badGateway, detail: "could not fetch signing keys for \(issuer)")
        case .invalidSignature:
            return .unauthorized("OIDC token signature is invalid")
        case .wrongAudience(let expected):
            return .unauthorized("OIDC token audience must include \(expected)")
        case .expired:
            return .unauthorized("OIDC token expired")
        case .notYetValid:
            return .unauthorized("OIDC token is not yet valid")
        case .claimsMismatch:
            return ProblemDetails(status: .forbidden, detail: "OIDC token claims do not match a trusted publisher")
        case .replayed:
            return .unauthorized("OIDC token was already used")
        }
    }
}

struct PublishTokenResponse: Encodable {
    var publishToken: String
}
