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

public enum OIDCDiscoveryError: Error, Equatable, Sendable {
    case requestFailed(String, UInt)
    case issuerMismatch
    case insecureJWKSURI
}

public struct OIDCKeySource: Sendable {
    private let resolve: @Sendable (String, any Client) async throws -> JWKS

    public init(_ resolve: @escaping @Sendable (_ issuer: String, _ client: any Client) async throws -> JWKS) {
        self.resolve = resolve
    }

    func jwks(issuer: String, client: any Client) async throws -> JWKS {
        try await resolve(issuer, client)
    }

    public static let discovery = OIDCKeySource { issuer, client in
        let configuration = try await fetch(
            OpenIDConfiguration.self, from: "\(issuer)/.well-known/openid-configuration", client: client)
        guard configuration.issuer == issuer else {
            throw OIDCDiscoveryError.issuerMismatch
        }
        guard URL(string: configuration.jwksURI)?.scheme == "https" else {
            throw OIDCDiscoveryError.insecureJWKSURI
        }
        return try await fetch(JWKS.self, from: configuration.jwksURI, client: client)
    }

    private static func fetch<T: Decodable>(_: T.Type, from url: String, client: any Client) async throws -> T {
        let response = try await client.get(URI(string: url))
        guard response.status == .ok, let body = response.body else {
            throw OIDCDiscoveryError.requestFailed(url, response.status.code)
        }
        return try JSONDecoder().decode(T.self, from: Data(buffer: body))
    }
}

private struct OpenIDConfiguration: Decodable {
    let issuer: String
    let jwksURI: String

    enum CodingKeys: String, CodingKey {
        case issuer
        case jwksURI = "jwks_uri"
    }
}
