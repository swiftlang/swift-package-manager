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

import Basics
import Foundation
import Testing

@testable import PackageModel

/// A source control package can have a dot in its name (`https://github.com/acme/foo.bar.git` is `foo.bar`) without
/// being a registry identity (`scope.name`). The legacy identity was a single case-insensitive string, so such a
/// name was the same identity however it was written down.
struct PackageIdentityDottedNameTests {
    private let derived = PackageIdentity(
        remoteSourceControl: SourceControlURL("https://github.com/acme/foo.bar.git")
    )

    private struct Box: Codable {
        var identity: PackageIdentity
    }

    // MARK: Behavior that holds today

    @Test
    func derivedNameKeepsTheDotAndHasNoNamespace() {
        #expect(self.derived.name == "foo.bar")
        #expect(self.derived.namespace == nil)
        #expect(self.derived.description == "foo.bar")
    }

    @Test
    func plainAndDerivedDescribeThemselvesTheSame() {
        let plain = PackageIdentity.plain("foo.bar")
        #expect(plain.description == "foo.bar")
        #expect(self.derived.description == plain.description)
    }

    @Test
    func encodesAsTheDottedString() throws {
        let data = try JSONEncoder().encode(Box(identity: self.derived))
        #expect(String(decoding: data, as: UTF8.self) == #"{"identity":"foo.bar"}"#)
    }

    @Test
    func decodedDottedIdentityKeepsItsDescription() throws {
        let decoded = try JSONDecoder().decode(Box.self, from: Data(#"{"identity":"foo.bar"}"#.utf8))
        #expect(decoded.identity.description == "foo.bar")
    }

    // MARK: Legacy parity (currently diverges, tracked as known issues)

    @Test
    func derivedAndPlainIdentitiesAreEqual() {
        let plain = PackageIdentity.plain("foo.bar")
        withKnownIssue(
            "`plain` splits at the first dot into a namespace and name; a name derived from a URL is not split, so they differ"
        ) {
            #expect(self.derived == plain)
            #expect(self.derived.hashValue == plain.hashValue)
        }
    }

    @Test
    func decodedIdentityFindsTheDerivedKeyInADictionary() throws {
        let resolved: [PackageIdentity: Int] = [self.derived: 1]
        let decoded = try JSONDecoder().decode(Box.self, from: Data(#"{"identity":"foo.bar"}"#.utf8))
        withKnownIssue(
            "an identity decoded from `Package.resolved` is built with `plain`, which differs from the derived key"
        ) {
            #expect(resolved[decoded.identity] == 1)
        }
    }

    @Test
    func dottedNameThatIsNotARegistryIdentityIsNotRegistryShaped() {
        // `acme` would be a valid scope, but a source control package is not a registry package.
        #expect(self.derived.kind == .remoteSourceControl(SourceControlURL("https://github.com/acme/foo.bar.git")))
        #expect(self.derived.registry == nil)
    }
}
