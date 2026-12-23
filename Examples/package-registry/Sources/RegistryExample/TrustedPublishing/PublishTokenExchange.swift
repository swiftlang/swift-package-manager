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

public enum PublishTokenExchangeError: Error, Equatable, Sendable {
    case noTrustedPublishers
    case malformedToken
    case untrustedIssuer(String)
    case keysUnavailable(String)
    case invalidSignature
    case wrongAudience(expected: String)
    case expired
    case notYetValid
    case claimsMismatch
    case replayed
}

public struct PublishTokenExchange: Sendable {
    let trustedPublishers: TrustedPublisherStore
    let publishTokens: PublishTokenStore
    let configuration: TrustedPublishingConfiguration
    let tokenGenerator: TokenGenerator
    private let replayGuard = OIDCTokenReplayGuard()

    public init(
        trustedPublishers: TrustedPublisherStore,
        publishTokens: PublishTokenStore,
        configuration: TrustedPublishingConfiguration,
        tokenGenerator: TokenGenerator = .secureRandom
    ) {
        self.trustedPublishers = trustedPublishers
        self.publishTokens = publishTokens
        self.configuration = configuration
        self.tokenGenerator = tokenGenerator
    }

    public func exchange(
        oidcToken: String,
        package: PackageIdentifier,
        version: PackageVersion,
        client: any Client
    ) async throws -> String {
        let now = configuration.now()
        let publishers = await trustedPublishers.publishers(for: package)
        guard !publishers.isEmpty else {
            throw PublishTokenExchangeError.noTrustedPublishers
        }
        let issuer = try await unverifiedIssuer(of: oidcToken)
        guard publishers.contains(where: { $0.issuer == issuer }) else {
            throw PublishTokenExchangeError.untrustedIssuer(issuer)
        }
        let claims = try await verifiedClaims(of: oidcToken, issuer: issuer, client: client, now: now)
        guard publishers.contains(where: { $0.authorizes(issuer: issuer, claims: claims.strings, version: version) }) else {
            throw PublishTokenExchangeError.claimsMismatch
        }
        guard await replayGuard.consume(oidcToken, expiresAt: claims.expiration.value, now: now) else {
            throw PublishTokenExchangeError.replayed
        }
        let publishToken = tokenGenerator.makeToken()
        let grant = PublishGrant(package: package, version: version, expiresAt: now + configuration.publishTokenLifetime)
        await publishTokens.add(grant, for: TokenHasher.hash(publishToken))
        return publishToken
    }

    private func unverifiedIssuer(of token: String) async throws -> String {
        do {
            return try await JWTKeyCollection().unverified(token, as: OIDCClaims.self).issuer.value
        } catch {
            throw PublishTokenExchangeError.malformedToken
        }
    }

    private func verifiedClaims(of token: String, issuer: String, client: any Client, now: Date) async throws -> OIDCClaims {
        let keys = try await signingKeys(for: issuer, client: client)
        let claims: OIDCClaims
        do {
            claims = try await keys.verify(token, as: OIDCClaims.self)
        } catch {
            throw PublishTokenExchangeError.invalidSignature
        }
        guard claims.audience.value.contains(configuration.audience) else {
            throw PublishTokenExchangeError.wrongAudience(expected: configuration.audience)
        }
        guard now < claims.expiration.value else {
            throw PublishTokenExchangeError.expired
        }
        guard claims.notBefore.map({ $0.value <= now }) ?? true else {
            throw PublishTokenExchangeError.notYetValid
        }
        return claims
    }

    private func signingKeys(for issuer: String, client: any Client) async throws -> JWTKeyCollection {
        do {
            let jwks = try await configuration.keySource.jwks(issuer: issuer, client: client)
            return try await JWTKeyCollection().add(jwks: jwks)
        } catch {
            throw PublishTokenExchangeError.keysUnavailable(issuer)
        }
    }
}
