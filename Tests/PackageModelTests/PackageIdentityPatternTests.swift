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
import Testing

@testable import PackageModel

/// Tests for `PURL.pattern(_:)`, `PURL.Pattern.matches(_:)`, `PURL.base` and `PURL.umbrella(using:)`.
///
/// A pattern is a predicate over PURLs. The namespace and name always have to match (ignoring case); `.location` and
/// `.version` are independent: listing one constrains only that field.
struct PackageIdentityPatternTests {
    private let acme = SourceControlURL("https://github.com/acme/foo")
    private let fork = SourceControlURL("https://gitlab.com/someone/foo")

    /// A package identity with an optional namespace, version and (remote source control) location.
    private func purl(
        _ name: String,
        namespace: String? = nil,
        version: String? = nil,
        location: SourceControlURL? = nil
    ) -> PURL {
        let base = PURL(
            scheme: PURL.swiftPackageScheme,
            type: PURL.swiftPackageType,
            namespace: namespace,
            name: name,
            version: version
        )
        return location.map { PURL(base, kind: .remoteSourceControl($0)) } ?? base
    }

    // MARK: Which fields a pattern constrains

    @Test
    func umbrellaMatchesEveryVersionAndLocationOfTheSamePackage() {
        let a = self.purl("foo", version: "1.0.0", location: self.acme)
        let otherVersion = self.purl("foo", version: "2.0.0", location: self.acme)
        let otherLocation = self.purl("foo", version: "1.0.0", location: self.fork)
        let otherName = self.purl("bar", version: "1.0.0", location: self.acme)

        let pattern = a.pattern()
        #expect(pattern.matches(a))
        #expect(pattern.matches(otherVersion))
        #expect(pattern.matches(otherLocation))
        #expect(!pattern.matches(otherName))
    }

    @Test
    func locationConstrainsTheLocationButNotTheVersion() {
        let a = self.purl("foo", version: "1.0.0", location: self.acme)
        let otherVersion = self.purl("foo", version: "2.0.0", location: self.acme)
        let otherLocation = self.purl("foo", version: "1.0.0", location: self.fork)

        let pattern = a.pattern([.location])
        #expect(pattern.matches(a))
        #expect(pattern.matches(otherVersion), "a different version at the same location still matches")
        #expect(!pattern.matches(otherLocation))
    }

    @Test
    func versionConstrainsTheVersionButNotTheLocation() {
        let a = self.purl("foo", version: "1.0.0", location: self.acme)
        let otherVersion = self.purl("foo", version: "2.0.0", location: self.acme)
        let otherLocation = self.purl("foo", version: "1.0.0", location: self.fork)

        let pattern = a.pattern([.version])
        #expect(pattern.matches(a))
        #expect(pattern.matches(otherLocation), "the same version from a different location still matches")
        #expect(!pattern.matches(otherVersion))
    }

    @Test
    func locationAndVersionTogetherIdentifyTheExactPackage() {
        let a = self.purl("foo", version: "1.0.0", location: self.acme)
        let otherVersion = self.purl("foo", version: "2.0.0", location: self.acme)
        let otherLocation = self.purl("foo", version: "1.0.0", location: self.fork)
        let otherName = self.purl("bar", version: "1.0.0", location: self.acme)

        let pattern = a.pattern([.location, .version])
        #expect(pattern.matches(a))
        #expect(!pattern.matches(otherVersion))
        #expect(!pattern.matches(otherLocation))
        #expect(!pattern.matches(otherName))
    }

    // MARK: Name and namespace

    @Test
    func nameAndNamespaceAreComparedIgnoringCase() {
        let lower = self.purl("foo", namespace: "github.com/acme", version: "1.0.0")
        let mixed = self.purl("FOO", namespace: "GitHub.com/ACME", version: "1.0.0")

        #expect(lower.pattern().matches(mixed))
        #expect(mixed.pattern().matches(lower))
    }

    @Test
    func namespaceIsAlwaysConstrained() {
        let withoutNamespace = self.purl("foo")
        let withNamespace = self.purl("foo", namespace: "github.com/acme")

        #expect(!withoutNamespace.pattern().matches(withNamespace))
        #expect(!withNamespace.pattern().matches(withoutNamespace))
    }

    // MARK: Fields that are absent

    @Test
    func locationConstraintFromALocationlessTemplateMatchesOnlyLocationlessPurls() {
        let template = self.purl("foo", version: "1.0.0")
        let located = self.purl("foo", version: "1.0.0", location: self.acme)
        let locationless = self.purl("foo", version: "2.0.0")

        let pattern = template.pattern([.location])
        #expect(pattern.matches(locationless))
        #expect(!pattern.matches(located))
    }

    @Test
    func versionConstraintFromAVersionlessTemplateMatchesOnlyVersionlessPurls() {
        let template = self.purl("foo", location: self.acme)
        let versioned = self.purl("foo", version: "1.0.0", location: self.acme)
        let versionless = self.purl("foo", location: self.fork)

        let pattern = template.pattern([.version])
        #expect(pattern.matches(versionless))
        #expect(!pattern.matches(versioned))
    }

    // MARK: Using a pattern over a collection

    @Test
    func patternSelectsEveryVersionOfAPackageFromADictionary() {
        let foo1 = self.purl("foo", version: "1.0.0", location: self.acme)
        let foo2 = self.purl("foo", version: "2.0.0", location: self.acme)
        let bar1 = self.purl("bar", version: "1.0.0", location: self.acme)
        let resolved: [PURL: String] = [foo1: "foo 1", foo2: "foo 2", bar1: "bar 1"]

        let everyFoo = resolved.filter { foo1.pattern().matches($0.key) }
        #expect(Set(everyFoo.values) == ["foo 1", "foo 2"])

        let onlyFoo2 = resolved.filter { foo2.pattern([.version]).matches($0.key) }
        #expect(Set(onlyFoo2.values) == ["foo 2"])
    }

    // MARK: `base` and `umbrella(using:)`

    @Test
    func baseDropsVersionQualifiersAndSubpathButKeepsTheKind() {
        let full = PURL(
            PURL(
                scheme: PURL.swiftPackageScheme,
                type: PURL.swiftPackageType,
                name: "foo",
                version: "1.0.0",
                qualifiers: ["arch": "arm64"],
                subpath: "Sources"
            ),
            kind: .remoteSourceControl(self.acme)
        )

        let base = full.base
        #expect(base.version == nil)
        #expect(base.qualifiers == nil)
        #expect(base.subpath == nil)
        #expect(base.kind == .remoteSourceControl(self.acme))
        #expect(base == self.purl("foo"), "the base is the name-only identity")
    }

    @Test
    func umbrellaUsingKeepsOnlyTheRequestedFields() {
        let full = PURL(
            scheme: PURL.swiftPackageScheme,
            type: PURL.swiftPackageType,
            name: "foo",
            version: "1.0.0",
            qualifiers: ["arch": "arm64"],
            subpath: "Sources"
        )

        let versionOnly = full.umbrella(using: [.version])
        #expect(versionOnly.version == "1.0.0")
        #expect(versionOnly.qualifiers == nil)
        #expect(versionOnly.subpath == nil)

        let qualifiersAndSubpath = full.umbrella(using: [.qualifiers, .subpath])
        #expect(qualifiersAndSubpath.version == nil)
        #expect(qualifiersAndSubpath.qualifiers == ["arch": "arm64"])
        #expect(qualifiersAndSubpath.subpath == "Sources")

        #expect(full.umbrella() == full.base)
    }
}
