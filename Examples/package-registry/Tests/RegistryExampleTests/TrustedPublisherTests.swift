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
@testable import RegistryExample

@Suite("TrustedPublisher")
struct TrustedPublisherTests {
    private let githubIssuer = "https://token.actions.githubusercontent.com"
    private let subject = ["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"]

    @Test func `an https issuer with a subject claim is accepted`() throws {
        let publisher = try TrustedPublisher(issuer: githubIssuer, claims: subject)
        #expect(publisher.issuer == githubIssuer)
        #expect(publisher.claims == subject)
    }

    @Test(arguments: [
        "http://token.actions.githubusercontent.com",
        "token.actions.githubusercontent.com",
        "https://",
        "",
    ])
    func `an issuer that is not an https URL is rejected`(issuer: String) {
        #expect(throws: TrustedPublisherError.invalidIssuer) {
            try TrustedPublisher(issuer: issuer, claims: subject)
        }
    }

    @Test(arguments: [
        [:],
        ["repository": "mona/LinkedList"],
        ["sub": ""],
    ])
    func `claims without a subject are rejected`(claims: [String: String]) {
        #expect(throws: TrustedPublisherError.missingSubject) {
            try TrustedPublisher(issuer: githubIssuer, claims: claims)
        }
    }

    @Test func `each publisher gets its own id`() throws {
        let first = try TrustedPublisher(issuer: githubIssuer, claims: subject)
        let second = try TrustedPublisher(issuer: githubIssuer, claims: subject)
        #expect(first.id != second.id)
    }
}

@Suite("TrustedPublisher authorization")
struct TrustedPublisherAuthorizationTests {
    private let issuer = "https://token.actions.githubusercontent.com"

    private func publisher(_ claims: [String: String]) throws -> TrustedPublisher {
        try TrustedPublisher(issuer: issuer, claims: claims)
    }

    @Test func `matching issuer and claims authorize`() throws {
        let publisher = try publisher(["sub": "job:release", "repository": "mona/LinkedList"])
        #expect(publisher.authorizes(
            issuer: issuer,
            claims: ["sub": "job:release", "repository": "mona/LinkedList"],
            version: try PackageVersion("1.0.0")
        ))
    }

    @Test func `the version placeholder is replaced with the requested version`() throws {
        let publisher = try publisher(["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"])
        #expect(publisher.authorizes(
            issuer: issuer,
            claims: ["sub": "repo:mona/LinkedList:ref:refs/tags/1.2.3"],
            version: try PackageVersion("1.2.3")
        ))
    }

    @Test func `a tag for another version does not authorize`() throws {
        let publisher = try publisher(["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"])
        #expect(!publisher.authorizes(
            issuer: issuer,
            claims: ["sub": "repo:mona/LinkedList:ref:refs/tags/1.2.3"],
            version: try PackageVersion("2.0.0")
        ))
    }

    @Test func `a branch named like a tag does not authorize`() throws {
        let publisher = try publisher(["sub": "repo:mona/LinkedList:ref:refs/tags/{version}"])
        #expect(!publisher.authorizes(
            issuer: issuer,
            claims: ["sub": "repo:mona/LinkedList:ref:refs/heads/x:ref:refs/tags/1.0.0"],
            version: try PackageVersion("1.0.0")
        ))
    }

    @Test func `another issuer does not authorize`() throws {
        let publisher = try publisher(["sub": "job:release"])
        #expect(!publisher.authorizes(
            issuer: "https://gitlab.com",
            claims: ["sub": "job:release"],
            version: try PackageVersion("1.0.0")
        ))
    }

    @Test func `a missing required claim does not authorize`() throws {
        let publisher = try publisher(["sub": "job:release", "environment": "production"])
        #expect(!publisher.authorizes(
            issuer: issuer,
            claims: ["sub": "job:release"],
            version: try PackageVersion("1.0.0")
        ))
    }

    @Test func `extra token claims are ignored`() throws {
        let publisher = try publisher(["sub": "job:release"])
        #expect(publisher.authorizes(
            issuer: issuer,
            claims: ["sub": "job:release", "actor": "mona"],
            version: try PackageVersion("1.0.0")
        ))
    }
}
