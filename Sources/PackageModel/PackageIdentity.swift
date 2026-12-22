//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2020 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import Foundation
import TSCBasic

// MARK: - PackageIdentity / PURL

public typealias PackageIdentity = PURL

public struct PURL: Codable, Equatable, Hashable, CustomStringConvertible, Sendable {
    // MARK: Spec fields

    public let scheme: String
    public let type: String
    public let namespace: String?
    public let name: String
    public let version: String?
    public let qualifiers: [String: String]?
    public let subpath: String?

    // MARK: Provenance (SwiftPM-specific, not part of the PURL spec)

    /// The kind of package this identity refers to and where it comes from, if known.
    public private(set) var kind: Kind?

    /// The display name set with `withDisplayName(_:)` (the manifest's name), if any.
    /// Like `kind`, it is not part of equality, hashing or the encoded form.
    private var overriddenDisplayName: String?

    /// The name to show for the package: the one set with `withDisplayName(_:)` if there is one,
    /// otherwise a name derived from the location the kind carries.
    public var displayName: String {
        if let name = self.overriddenDisplayName {
            return name
        }
        switch self.kind {
        case .root(let path), .fileSystem(let path), .localSourceControl(let path):
            return Self.defaultName(fromPath: path)
        case .remoteSourceControl(let url):
            return Self.defaultName(fromURL: url)
        case .registry, .none:
            // FIXME: this is a placeholder
            return self.description
        }
    }

    /// A copy of this identity that shows the given name (the manifest's name) instead of the derived one.
    public func withDisplayName(_ name: String) -> PURL {
        var copy = self
        copy.overriddenDisplayName = name
        return copy
    }

    // MARK: Initializers
    // todo bp; to make scheme and type have default properties
    public init(
        scheme: String,
        type: String,
        namespace: String? = nil,
        name: String,
        version: String? = nil,
        qualifiers: [String: String]? = nil,
        subpath: String? = nil
    ) {
        self.scheme = scheme
        self.type = type
        self.namespace = namespace
        self.name = name
        self.version = version
        self.qualifiers = qualifiers?.isEmpty == true ? nil : qualifiers
        self.subpath = subpath
    }

    // MARK: Equatable & Hashable

    // Equality and hashing are case-insensitive on `scheme`, `type`, `namespace` and `name`, matching the legacy
    // `PackageIdentity` (package names and scopes are case-insensitive: `mona` ≍ `MONA`, which is how SwiftPM
    // treats package identities everywhere). The original casing is still stored and shown in
    // `description`/`purlString`, so output such as an SBOM keeps the case it was given. `version`, `qualifiers`
    // and `subpath` stay case-sensitive. `kind` (provenance) is never part of equality or hashing, which is also
    // why these are custom rather than synthesized.
    public static func == (lhs: PURL, rhs: PURL) -> Bool {
        lhs.scheme.lowercased() == rhs.scheme.lowercased()
            && lhs.type.lowercased() == rhs.type.lowercased()
            && lhs.namespace?.lowercased() == rhs.namespace?.lowercased()
            && lhs.name.lowercased() == rhs.name.lowercased()
            && lhs.version == rhs.version
            && lhs.qualifiers == rhs.qualifiers
            && lhs.subpath == rhs.subpath
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(self.scheme.lowercased())
        hasher.combine(self.type.lowercased())
        hasher.combine(self.namespace?.lowercased())
        hasher.combine(self.name.lowercased())
        hasher.combine(self.version)
        hasher.combine(self.qualifiers)
        hasher.combine(self.subpath)
    }

    // MARK: Parsing

    public struct ParsingError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// Parses a PURL string of the form `scheme:type/namespace/name@version?qualifiers#subpath`.
    public init(purlString: String) throws {
        var remainder = Substring(purlString)

        // subpath: everything after the first '#'
        var subpath: String?
        if let idx = remainder.firstIndex(of: "#") {
            let raw = remainder[remainder.index(after: idx)...]
            let joined = raw.split(separator: "/")
                .filter { $0 != "." && $0 != ".." }
                .compactMap { $0.removingPercentEncoding }
                .joined(separator: "/")
            subpath = joined.isEmpty ? nil : joined
            remainder = remainder[..<idx]
        }

        // qualifiers: everything after the first '?', as key=value pairs split on '&'
        var qualifiers: [String: String]?
        if let idx = remainder.firstIndex(of: "?") {
            var pairs = [String: String]()
            for pair in remainder[remainder.index(after: idx)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                // Per spec, qualifiers with empty values are dropped.
                guard kv.count == 2, !kv[1].isEmpty, let value = kv[1].removingPercentEncoding else {
                    continue
                }
                // Per spec, qualifier keys are case-insensitive.
                pairs[kv[0].lowercased()] = value
            }
            qualifiers = pairs.isEmpty ? nil : pairs
            remainder = remainder[..<idx]
        }

        // scheme
        guard let colon = remainder.firstIndex(of: ":") else {
            throw ParsingError(description: "missing scheme in '\(purlString)'")
        }
        let scheme = remainder[..<colon].lowercased()
        guard scheme == PURL.swiftPackageScheme else {
            throw ParsingError(description: "invalid scheme '\(scheme)', expected '\(PURL.swiftPackageScheme)'")
        }
        remainder = remainder[remainder.index(after: colon)...]
        // Per spec, redundant leading slashes (e.g. `pkg://type/...`) are allowed.
        remainder = remainder.drop(while: { $0 == "/" })

        // type
        guard let slash = remainder.firstIndex(of: "/") else {
            throw ParsingError(description: "missing type or name in '\(purlString)'")
        }
        let type = remainder[..<slash].lowercased()
        guard !type.isEmpty else {
            throw ParsingError(description: "empty type in '\(purlString)'")
        }
        remainder = remainder[remainder.index(after: slash)...]

        // version: everything after the last '@'
        var version: String?
        if let at = remainder.lastIndex(of: "@") {
            version = remainder[remainder.index(after: at)...].removingPercentEncoding
            remainder = remainder[..<at]
        }

        // name is the last path segment, namespace is whatever precedes it
        var segments = remainder.split(separator: "/", omittingEmptySubsequences: true)
        guard let rawName = segments.popLast(), let name = rawName.removingPercentEncoding else {
            throw ParsingError(description: "missing name in '\(purlString)'")
        }
        let namespace = segments.isEmpty
            ? nil
            : segments.compactMap { $0.removingPercentEncoding }.joined(separator: "/")

        self.init(
            scheme: scheme,
            type: type,
            namespace: namespace,
            name: name,
            version: version,
            qualifiers: qualifiers,
            subpath: subpath
        )
    }

    // MARK: String representations

    /// The legacy package-identity description: `scope.name` for registry packages, otherwise the
    /// lowercased default package name (e.g. `swift-nio`). This is what `PackageIdentity.description`
    /// has always produced, so diagnostics, on-disk paths and persisted formats are unchanged.
    /// Use `purlString` for the full package URL string.
    public var description: String {
        self.shortDescription
    }

    /// The full package URL string, e.g. `pkg:swift/github.com/apple/swift-nio@1.0.0`.
    public var purlString: String {
        var result = "\(scheme):\(type)"
        if let namespace {
            result += "/\(namespace)"
        }
        result += "/\(self.name)"
        if let version, version != "unknown" {
            result += "@\(version)"
        }
        if let qualifiers, !qualifiers.isEmpty {
            let qualifierPairs = qualifiers.map { "\($0.key)=\($0.value)" }.sorted()
            result += "?" + qualifierPairs.joined(separator: "&")
        }
        if let subpath {
            result += "#\(subpath)"
        }
        return result
    }

    /// The short, human-readable form that the legacy `PackageIdentity.description` produced:
    /// `scope.name` for registry packages, otherwise just the (lowercased) default package name,
    /// e.g. `swift-nio` for `pkg:swift/github.com/apple/swift-nio`.
    // TODO: case policy (final cleanup). Derived identities keep their location's case in `name`, but the legacy
    // `description` was lowercased and is persisted. Likely: keep case in the PURL fields, lowercase only here.
    public var shortDescription: String {
        if let namespace, self.registry != nil {
            return "\(namespace).\(self.name)"
        }
        return self.name
    }
}

// MARK: Creating package identities

extension PURL {
    // MARK: Constants

    public static let swiftPackageScheme = "pkg"
    public static let swiftPackageType = "swift"
    // tbd; SBOM implementation maintains a github.com/ namespace for remote source control URLs

    // MARK: Plain names

    /// Creates an identity from a plain name, as the legacy `PackageIdentity.plain(_:)` did.
    /// A `scope.name` string is split into a namespace and name (a registry identity); anything else
    /// becomes a bare name. The original casing is preserved (equality and hashing are case-insensitive).
    public static func plain(_ id: String) -> PURL {
        let components = id.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: true)
        if components.count == 2,
           let scope = components.first.map(String.init),
           let name = components.last.map(String.init) {
            return PURL(scheme: swiftPackageScheme, type: swiftPackageType, namespace: scope, name: name)
        }
        return PURL(scheme: swiftPackageScheme, type: swiftPackageType, name: id)
    }

    // MARK: Locations

    /// The single place identities are derived from a location: the lowercased default name of the location
    /// (matching the legacy identity's case-insensitive comparison). `kind` records where the package comes
    /// from, and is `nil` for the legacy, kind-less initializers below.
    ///
    /// The identity is intentionally namespace-free so it unifies with bare-name lookups
    /// (`.plain("swift-nio")`, `.product(package:)`, CLI package names) exactly as the legacy
    /// `PackageIdentity` did. `namespace(fromRepositoryLocation:)` is kept for when the namespace
    /// becomes part of the identity key (todo bp).
    private init(location: String, kind: Kind?) {
        self.init(
            scheme: Self.swiftPackageScheme,
            type: Self.swiftPackageType,
            // namespace: Self.namespace(fromRepositoryLocation: location),  // todo bp: re-enable with namespace-aware keys
            name: Self.defaultName(fromLocation: location)
        )
        self.kind = kind
    }

    // Legacy `PackageIdentity` initializers, temporarily commented out to surface every remaining call site
    // as a build error. Prefer the typed initializers (`init(root:)`, `init(fileSystem:)`,
    // `init(localSourceControl:)`, `init(remoteSourceControl:)`), which know the kind; `init(urlString:)` and
    // `init(path:)` cannot, so they record none.

    // // FIXME: deprecate; use `init(remoteSourceControl:)`.
    // public init(url: SourceControlURL) {
    //     self.init(remoteSourceControl: url)
    // }
    //
    // // FIXME: deprecate; use a typed initializer.
    // public init(urlString: String) {
    //     self.init(location: urlString, kind: nil)
    // }
    //
    // // FIXME: deprecate; use a typed initializer.
    // public init(path: Basics.AbsolutePath) {
    //     self.init(location: path.pathString, kind: nil)
    // }

    // MARK: Default package name

    /// Computes the default name of a package given its URL. The case is preserved.
    public static func defaultName(fromURL url: SourceControlURL) -> String {
        defaultName(fromLocation: url.absoluteString)
    }

    /// Computes the default name of a package given its path. The case is preserved.
    public static func defaultName(fromPath path: Basics.AbsolutePath) -> String {
        defaultName(fromLocation: path.pathString)
    }

    /// Computes the default name of a package given its location: the last path component, ignoring a
    /// trailing separator and a `.git` suffix. The case is preserved; the location-based initializers lowercase
    /// it for identities, while target dependency name lookups need the original case.
    public static func defaultName(fromLocation url: String) -> String {
        #if os(Windows)
        let isSeparator: (Character) -> Bool = { $0 == "/" || $0 == "\\" }
        #else
        let isSeparator: (Character) -> Bool = { $0 == "/" }
        #endif

        // Get the last path component of the URL.
        // Drop the last character in case it's a trailing slash.
        var endIndex = url.endIndex
        if let lastCharacter = url.last, isSeparator(lastCharacter) {
            endIndex = url.index(before: endIndex)
        }

        let separatorIndex = url[..<endIndex].lastIndex(where: isSeparator)
        let startIndex = separatorIndex.map { url.index(after: $0) } ?? url.startIndex
        var lastComponent = url[startIndex ..< endIndex]

        // Strip `.git` suffix if present.
        if lastComponent.hasSuffix(".git") {
            lastComponent = lastComponent.dropLast(4)
        }

        return String(lastComponent)
    }

    // MARK: Namespace derivation

    /// Derives a namespace from a package's repository location. This mirrors the heuristics
    /// used by the SBOM extractor so that SBOM output stays the same.
    public static func namespace(fromRepositoryLocation location: String) -> String? {
        // Local absolute file system paths: no namespace.
        if location.hasPrefix("/") {
            return nil
        }
        // SSH URLs (git@host:org/repo.git or git@host:org/repo)
        let sshPattern = #"^[^@]+@([^:]+):([^/]+)(?:/.*)?$"#
        if let regex = try? NSRegularExpression(pattern: sshPattern, options: []),
           let match = regex.firstMatch(in: location, options: [], range: NSRange(location.startIndex..., in: location)),
           match.numberOfRanges == 3,
           let hostRange = Range(match.range(at: 1), in: location),
           let orgRange = Range(match.range(at: 2), in: location)
        {
            return "\(location[hostRange])/\(location[orgRange])"
        }
        // HTTP/HTTPS URLs: host/org
        if let url = URL(string: location), let host = url.host {
            let pathComponents = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if pathComponents.count >= 2 {
                return "\(host)/\(pathComponents[0])"
            }
        }
        // com.example.package-name format
        if location.contains("."), !location.contains("://"), !location.contains("@") {
            let components = location.components(separatedBy: ".")
            if components.count >= 2 {
                return components.dropLast().joined(separator: ".")
            }
        }
        return nil
    }

}

// MARK: Kind

extension PURL {
    /// The kind of package an identity refers to. This mirrors `PackageReference.Kind` (the kind and its
    /// location live together), so that `PackageReference` can eventually be replaced by the identity itself.
    ///
    /// Unlike `PackageReference.Kind.registry`, `.registry` has no payload: the identity (scope and name)
    /// is already the registry identity, and the stored `kind` cannot contain a `PURL`.
    // Codable: see `extension PURL.Kind` below, which keeps `PackageReference.Kind`'s encoding.
    public enum Kind: Codable, Hashable, Sendable, CustomStringConvertible {
        /// A root package.
        case root(Basics.AbsolutePath)

        /// A non-root local package.
        case fileSystem(Basics.AbsolutePath)

        /// A local source package.
        case localSourceControl(Basics.AbsolutePath)

        /// A remote source package.
        case remoteSourceControl(SourceControlURL)

        /// A package from a registry.
        case registry

        // todo bp; to give richer types here, populates qualifiers field.
        public struct Qualifier: ExpressibleByStringLiteral {
            public enum Key: String, CaseIterable {
                case vcsURL = "vcs_url"
                case repositoryURL = "repository_url"
                case downloadURL = "download_url"
            }

            public var value: String

            public init(stringLiteral: String) {
                self.value = stringLiteral
            }

            public init(_ stringLiteral: String) {
                self.init(stringLiteral: stringLiteral)
            }
        }

        /// The location as a string, or `nil` for registry packages, which have no intrinsic location.
        public var locationString: String? {
            switch self {
            case .root(let path), .fileSystem(let path), .localSourceControl(let path):
                return path.pathString
            case .remoteSourceControl(let url):
                return url.absoluteString
            case .registry:
                return nil
            }
        }

        public var canonicalLocation: CanonicalPackageLocation? {
            self.locationString.map(CanonicalPackageLocation.init)
        }

        public var isRoot: Bool {
            if case .root = self { return true }
            return false
        }

        /// Matches `PackageReference.Kind.isRemote`: local source control packages are cloned and fetched
        /// like remote ones, so they count as remote; root and file system packages do not.
        public var isRemote: Bool {
            switch self {
            case .registry, .remoteSourceControl, .localSourceControl:
                return true
            case .root, .fileSystem:
                return false
            }
        }

        public var description: String {
            switch self {
            case .root(let path):
                return "root \(path)"
            case .fileSystem(let path):
                return "fileSystem \(path)"
            case .localSourceControl(let path):
                return "localSourceControl \(path)"
            case .remoteSourceControl(let url):
                return "remoteSourceControl \(url)"
            case .registry:
                return "registry"
            }
        }

        public var qualifiers: [Qualifier.Key: Qualifier] {
            switch self {
            case .fileSystem, .root, .registry:
                return [:]
            case .remoteSourceControl(let url):
                // todo bp; check spec for vcs url
                return [.vcsURL: Qualifier("git+\(url.absoluteString)")]
            case .localSourceControl(let path):
                // todo bp; check spec for vcs url
                return [.vcsURL: Qualifier("git+file://\(path.pathString)")]
            }
        }
    }

    /// The location of the package, if known. Registry and name-only identities have none.
    public var locationString: String? {
        self.kind?.locationString
    }

    public var canonicalLocation: CanonicalPackageLocation? {
        self.kind?.canonicalLocation
    }

    /// Whether this identity and `other` name the same package from the same location.
    ///
    /// Identity equality ignores the location. This also compares the canonical location and, for remote source
    /// control, the canonical URL (which, unlike the canonical location, is sensitive to the scheme). Packages
    /// without a location (registry, name-only) compare by their identity string instead, as `PackageReference` did.
    public func equalsIncludingLocation(_ other: PackageIdentity) -> Bool {
        if self != other {
            return false
        }
        let lhs = self.canonicalLocation ?? CanonicalPackageLocation(self.description)
        let rhs = other.canonicalLocation ?? CanonicalPackageLocation(other.description)
        if lhs != rhs {
            return false
        }
        switch (self.kind, other.kind) {
        case (.remoteSourceControl(let lurl)?, .remoteSourceControl(let rurl)?):
            return lurl.canonicalURL == rurl.canonicalURL
        default:
            return true
        }
    }

    // MARK: Complete (kind-bearing) initializers
    //
    // These know where the package comes from, so the identity is "complete". They all go through the single
    // private `init(location:kind:)`, which derives the identity from the location.

    public init(root path: Basics.AbsolutePath) {
        self.init(location: path.pathString, kind: .root(path))
    }

    public init(fileSystem path: Basics.AbsolutePath) {
        self.init(location: path.pathString, kind: .fileSystem(path))
    }

    public init(localSourceControl path: Basics.AbsolutePath) {
        self.init(location: path.pathString, kind: .localSourceControl(path))
    }

    public init(remoteSourceControl url: SourceControlURL) {
        self.init(location: url.absoluteString, kind: .remoteSourceControl(url))
    }

    /// Attaches a kind to an existing identity, keeping its name. This is for code that has an identity and,
    /// separately, the kind of the package it names (for example a manifest), so that the identity is "complete".
    public init(_ identity: PURL, kind: Kind) {
        self = identity
        self.kind = kind
    }

    /// Marks an existing (scope.name) identity as coming from a registry.
    public init(registry identity: PURL) {
        self.init(identity, kind: .registry)
    }

    public var isRemote: Bool {
        return self.kind?.isRemote ?? false
    }

    public var isRoot: Bool {
        return self.kind?.isRoot ?? false
    }
}

// MARK: RegistryIdentity

extension PackageIdentity {
    public struct RegistryIdentity: Hashable, CustomStringConvertible, Sendable {
        public let scope: PackageIdentity.Scope
        public let name: PackageIdentity.Name
        public let underlying: PackageIdentity

        public var description: String {
            self.underlying.shortDescription
        }
    }
}

extension PURL {
    public var registry: PackageIdentity.RegistryIdentity? {
        guard let namespace = self.namespace,
              let scope = PackageIdentity.Scope(namespace),
              let name = PackageIdentity.Name(self.name)
              else {
            return .none
        }

        return PackageIdentity.RegistryIdentity(
            scope: scope,
            name: name,
            underlying: self
        )
    }

    public var isRegistry: Bool {
        self.registry != nil
    }
}

// MARK: Scope & Name

extension PackageIdentity {
    /// Provides a namespace for related packages within a package registry.
    public struct Scope: LosslessStringConvertible, Hashable, Equatable, Comparable, ExpressibleByStringLiteral,
        Sendable
    {
        public let description: String

        public init(validating description: String) throws {
            guard !description.isEmpty else {
                throw StringError("The minimum length of a package scope is 1 character.")
            }

            guard description.count <= 39 else {
                throw StringError("The maximum length of a package scope is 39 characters.")
            }

            for (index, character) in zip(description.indices, description) {
                guard character.isASCII,
                      character.isLetter ||
                      character.isNumber ||
                      character == "-"
                else {
                    throw StringError("A package scope consists of alphanumeric characters and hyphens.")
                }

                if character.isPunctuation {
                    switch (index, description.index(after: index)) {
                    case (description.startIndex, _):
                        throw StringError("Hyphens may not occur at the beginning of a scope.")
                    case (_, description.endIndex):
                        throw StringError("Hyphens may not occur at the end of a scope.")
                    case (_, let nextIndex) where description[nextIndex].isPunctuation:
                        throw StringError("Hyphens may not occur consecutively within a scope.")
                    default:
                        continue
                    }
                }
            }

            self.description = description
        }

        public init?(_ description: String) {
            guard let scope = try? Scope(validating: description) else { return nil }
            self = scope
        }

        fileprivate init?(_ substring: String.SubSequence?) {
            guard let substring else { return nil }
            self.init(String(substring))
        }

        // MARK: - Equatable & Comparable

        private func compare(to other: Scope) -> ComparisonResult {
            // Package scopes are case-insensitive (for example, `mona` ≍ `MONA`).
            self.description.caseInsensitiveCompare(other.description)
        }

        public static func == (lhs: Scope, rhs: Scope) -> Bool {
            lhs.compare(to: rhs) == .orderedSame
        }

        public static func < (lhs: Scope, rhs: Scope) -> Bool {
            lhs.compare(to: rhs) == .orderedAscending
        }

        public static func > (lhs: Scope, rhs: Scope) -> Bool {
            lhs.compare(to: rhs) == .orderedDescending
        }

        // MARK: - Hashable

        public func hash(into hasher: inout Hasher) {
            hasher.combine(self.description.lowercased())
        }

        // MARK: - ExpressibleByStringLiteral

        public init(stringLiteral value: StringLiteralType) {
            try! self.init(validating: value)
        }
    }

    /// Uniquely identifies a package in a scope
    public struct Name: LosslessStringConvertible, Hashable, Equatable, Comparable, ExpressibleByStringLiteral,
        Sendable
    {
        public let description: String

        public init(validating description: String) throws {
            guard !description.isEmpty else {
                throw StringError("The minimum length of a package name is 1 character.")
            }

            guard description.count <= 100 else {
                throw StringError("The maximum length of a package name is 100 characters.")
            }

            for (index, character) in zip(description.indices, description) {
                guard character.isASCII,
                      character.isLetter ||
                      character.isNumber ||
                      character == "-" ||
                      character == "_"
                else {
                    throw StringError("A package name consists of alphanumeric characters, underscores, and hyphens.")
                }

                if character.isPunctuation {
                    switch (index, description.index(after: index)) {
                    case (description.startIndex, _):
                        throw StringError("Hyphens and underscores may not occur at the beginning of a name.")
                    case (_, description.endIndex):
                        throw StringError("Hyphens and underscores may not occur at the end of a name.")
                    case (_, let nextIndex) where description[nextIndex].isPunctuation:
                        throw StringError("Hyphens and underscores may not occur consecutively within a name.")
                    default:
                        continue
                    }
                }
            }

            self.description = description
        }

        public init?(_ description: String) {
            guard let name = try? Name(validating: description) else { return nil }
            self = name
        }

        fileprivate init?(_ substring: String.SubSequence?) {
            guard let substring else { return nil }
            self.init(String(substring))
        }

        // MARK: - Equatable & Comparable

        private func compare(to other: Name) -> ComparisonResult {
            // Package scopes are case-insensitive (for example, `LinkedList` ≍ `LINKEDLIST`).
            self.description.caseInsensitiveCompare(other.description)
        }

        public static func == (lhs: Name, rhs: Name) -> Bool {
            lhs.compare(to: rhs) == .orderedSame
        }

        public static func < (lhs: Name, rhs: Name) -> Bool {
            lhs.compare(to: rhs) == .orderedAscending
        }

        public static func > (lhs: Name, rhs: Name) -> Bool {
            lhs.compare(to: rhs) == .orderedDescending
        }

        // MARK: - Hashable

        public func hash(into hasher: inout Hasher) {
            hasher.combine(self.description.lowercased())
        }

        // MARK: - ExpressibleByStringLiteral

        public init(stringLiteral value: StringLiteralType) {
            try! self.init(validating: value)
        }
    }
}

// MARK: Codable

extension PURL.Kind {
    // Same encoding as `PackageReference.Kind`, so `Manifest`'s encoded `packageKind` (e.g. in `dump-package`) is
    // unchanged: a keyed container with the case as the key and the payload in a nested unkeyed container.
    private enum CodingKeys: String, CodingKey {
        case root, fileSystem, localSourceControl, remoteSourceControl, registry
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .root(let path):
            var unkeyedContainer = container.nestedUnkeyedContainer(forKey: .root)
            try unkeyedContainer.encode(path)
        case .fileSystem(let path):
            var unkeyedContainer = container.nestedUnkeyedContainer(forKey: .fileSystem)
            try unkeyedContainer.encode(path)
        case .localSourceControl(let path):
            var unkeyedContainer = container.nestedUnkeyedContainer(forKey: .localSourceControl)
            try unkeyedContainer.encode(path)
        case .remoteSourceControl(let url):
            var unkeyedContainer = container.nestedUnkeyedContainer(forKey: .remoteSourceControl)
            try unkeyedContainer.encode(url)
        case .registry:
            // `PackageReference.Kind` wrote `isRoot` here (always `false` for a registry package); keep it.
            var unkeyedContainer = container.nestedUnkeyedContainer(forKey: .registry)
            try unkeyedContainer.encode(self.isRoot)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "expected a package kind")
            )
        }
        var payload = try container.nestedUnkeyedContainer(forKey: key)
        switch key {
        case .root:
            self = .root(try payload.decode(Basics.AbsolutePath.self))
        case .fileSystem:
            self = .fileSystem(try payload.decode(Basics.AbsolutePath.self))
        case .localSourceControl:
            self = .localSourceControl(try payload.decode(Basics.AbsolutePath.self))
        case .remoteSourceControl:
            self = .remoteSourceControl(try payload.decode(SourceControlURL.self))
        case .registry:
            self = .registry
        }
    }
}

extension PURL {
    // A package identity is encoded as a single string (its `description`), exactly as the legacy `PackageIdentity`
    // was, so `Package.resolved`, `workspace-state.json`, package collections, `dump-package` and the other
    // persisted or user-visible formats are unchanged. The string is the short name (`scope.name` for registry
    // packages), so it does not carry the kind or the full PURL; use `purlString` for that.
    // Decoding therefore yields a name-only identity (no kind), which is what the legacy initializer produced.

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self = .plain(try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.description)
    }
}

// MARK: Comparable

extension PURL: Comparable {
    public static func < (lhs: Self, rhs: Self) -> Bool {
        // Order by the full PURL, case-insensitively so ordering stays consistent with the case-insensitive `==`.
        lhs.purlString.lowercased() < rhs.purlString.lowercased()
    }
}



// MARK: - Canonical package location

/// A canonicalized package location.
///
/// A package may declare external packages as dependencies in its manifest.
/// Each external package is uniquely identified by the location of its source code.
///
/// An external package dependency may itself have one or more external package dependencies,
/// known as _transitive dependencies_.
/// When multiple packages have dependencies in common,
/// Swift Package Manager determines which version of that package should be used
/// (if any exist that satisfy all specified requirements)
/// in a process called package resolution.
///
/// External package dependencies are located by a URL
/// (which may be an implicit `file://` URL in the form of a file path).
/// For the purposes of package resolution,
/// package URLs are case-insensitive (mona ≍ MONA)
/// and normalization-insensitive (n + ◌̃ ≍ ñ).
/// Swift Package Manager takes additional steps to canonicalize URLs
/// to resolve insignificant differences between URLs.
/// For example,
/// the URLs `https://example.com/Mona/LinkedList` and `git@example.com:mona/linkedlist`
/// are equivalent, in that they both resolve to the same source code repository,
/// despite having different scheme, authority, and path components.
///
/// The `PackageIdentity` type canonicalizes package locations by
/// performing the following operations:
///
/// * Removing the scheme component, if present
///   ```
///   https://example.com/mona/LinkedList → example.com/mona/LinkedList
///   ```
/// * Removing the userinfo component (preceded by `@`), if present:
///   ```
///   git@example.com/mona/LinkedList → example.com/mona/LinkedList
///   ```
/// * Removing the port subcomponent, if present:
///   ```
///   example.com:443/mona/LinkedList → example.com/mona/LinkedList
///   ```
/// * Replacing the colon (`:`) preceding the path component in "`scp`-style" URLs:
///   ```
///   git@example.com:mona/LinkedList.git → example.com/mona/LinkedList
///   ```
/// * Expanding the tilde (`~`) to the provided user, if applicable:
///   ```
///   ssh://mona@example.com/~/LinkedList.git → example.com/~mona/LinkedList
///   ```
/// * Removing percent-encoding from the path component, if applicable:
///   ```
///   example.com/mona/%F0%9F%94%97List → example.com/mona/🔗List
///   ```
/// * Removing the `.git` file extension from the path component, if present:
///   ```
///   example.com/mona/LinkedList.git → example.com/mona/LinkedList
///   ```
/// * Removing the trailing slash (`/`) in the path component, if present:
///   ```
///   example.com/mona/LinkedList/ → example.com/mona/LinkedList
///   ```
/// * Removing the fragment component (preceded by `#`), if present:
///   ```
///   example.com/mona/LinkedList#installation → example.com/mona/LinkedList
///   ```
/// * Removing the query component (preceded by `?`), if present:
///   ```
///   example.com/mona/LinkedList?utm_source=forums.swift.org → example.com/mona/LinkedList
///   ```
/// * Adding a leading slash (`/`) for `file://` URLs and absolute file paths:
///   ```
///   file:///Users/mona/LinkedList → /Users/mona/LinkedList
///   ```
public struct CanonicalPackageLocation: Equatable, CustomStringConvertible, Hashable {
    /// A textual representation of this instance.
    public let description: String

    /// Instantiates an instance of the conforming type from a string representation.
    public init(_ string: String) {
        self.description = computeCanonicalLocation(string).description
    }
}

// MARK: Canonical package URL

/// Similar to `CanonicalPackageLocation` but differentiates based on the scheme.
public struct CanonicalPackageURL: Equatable, CustomStringConvertible {
    public let description: String
    public let scheme: String?

    public init(_ string: String) {
        let location = computeCanonicalLocation(string)
        self.description = location.description
        self.scheme = location.scheme
    }
}

private func computeCanonicalLocation(_ string: String) -> (description: String, scheme: String?) {
    var description = string.precomposedStringWithCanonicalMapping.lowercased()

    // Remove the scheme component, if present.
    let detectedScheme = description.dropSchemeComponentPrefixIfPresent()
    var scheme = detectedScheme

    // Remove the userinfo subcomponent (user / password), if present.
    if case (let user, _)? = description.dropUserinfoSubcomponentPrefixIfPresent() {
        // If a user was provided, perform tilde expansion, if applicable.
        description.replaceFirstOccurrenceIfPresent(of: "/~/", with: "/~\(user)/")

        if user == "git", scheme == nil {
            scheme = "ssh"
        }
    }

    // Remove the port subcomponent, if present.
    description.removePortComponentIfPresent()

    // Remove the fragment component, if present.
    description.removeFragmentComponentIfPresent()

    // Remove the query component, if present.
    description.removeQueryComponentIfPresent()

    // Accommodate "`scp`-style" SSH URLs
    if detectedScheme == nil || detectedScheme == "ssh" {
        description.replaceFirstOccurrenceIfPresent(of: ":", before: description.firstIndex(of: "/"), with: "/")
    }

    // Split the remaining string into path components,
    // filtering out empty path components and removing valid percent encodings.
    var components = description.split(omittingEmptySubsequences: true, whereSeparator: isSeparator)
        .compactMap { $0.removingPercentEncoding ?? String($0) }

    // Remove the `.git` suffix from the last path component.
    var lastPathComponent = components.popLast() ?? ""
    lastPathComponent.removeSuffixIfPresent(".git")
    components.append(lastPathComponent)

    description = components.joined(separator: "/")

    // Prepend a leading slash for file URLs and paths
    if detectedScheme == "file" || string.first.flatMap(isSeparator) ?? false {
        scheme = "file"
        description.insert("/", at: description.startIndex)
    }

    return (description, scheme)
}

// MARK: - PURL Keys

extension PURL {
    public struct Umbrella: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let location = Umbrella(rawValue: 1 << 0)
        public static let version = Umbrella(rawValue: 1 << 1)
        public static let qualifiers = Umbrella(rawValue: 1 << 2)
        public static let subpath = Umbrella(rawValue: 1 << 3)
    }

    public var base: PURL {
        let base = PURL(scheme: self.scheme, type: self.type, namespace: self.namespace, name: self.name)
        return kind.map({ PURL(base, kind: $0) }) ?? base
    }

    public struct Pattern: Sendable {
        let template: PURL
        let umbrella: Umbrella

        public func matches(_ other: PURL) -> Bool {
            self.template.namespace?.lowercased() == other.namespace?.lowercased() &&
            self.template.name.lowercased() == other.name.lowercased() &&
            self.matches(location: other.locationString) &&
            self.matches(version: other.version)
            // todo bp; qualifiers and subpath tbd
        }

        private func matches(location other: String?) -> Bool {
            guard umbrella.contains(.location) else {
                return true
            }

            return self.template.locationString == other
        }

        private func matches(version other: String?) -> Bool {
            guard umbrella.contains(.version) else {
                return true
            }

            return self.template.version == other
        }
    }

    public func pattern(_ umbrella: Umbrella = []) -> Pattern {
        return Pattern(template: self, umbrella: umbrella)
    }

    public func umbrella(using umbrella: Umbrella = []) -> PURL {
        guard !umbrella.isEmpty else {
            return self.base
        }

        return PURL(
            scheme: self.scheme,
            type: self.type,
            namespace: self.namespace,
            name: self.name,
            version: umbrella.contains(.version) ? self.version : nil,
            qualifiers: umbrella.contains(.qualifiers) ? self.qualifiers : nil,
            subpath: umbrella.contains(.subpath) ? self.subpath : nil,
//            locationString: umbrella.contains(.location) ? self.locationString : nil
        )
    }
}

#if os(Windows)
fileprivate let isSeparator: (Character) -> Bool = { $0 == "/" || $0 == "\\" }
#else
fileprivate let isSeparator: (Character) -> Bool = { $0 == "/" }
#endif

// MARK: Canonicalization helpers

extension Character {
    fileprivate var isDigit: Bool {
        switch self {
        case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
            return true
        default:
            return false
        }
    }

    fileprivate var isAllowedInURLScheme: Bool {
        isLetter || self.isDigit || self == "+" || self == "-" || self == "."
    }
}

extension String {
    @discardableResult
    private mutating func removePrefixIfPresent<T: StringProtocol>(_ prefix: T) -> Bool {
        guard hasPrefix(prefix) else { return false }
        removeFirst(prefix.count)
        return true
    }

    @discardableResult
    fileprivate mutating func removeSuffixIfPresent<T: StringProtocol>(_ suffix: T) -> Bool {
        guard hasSuffix(suffix) else { return false }
        removeLast(suffix.count)
        return true
    }

    @discardableResult
    fileprivate mutating func dropSchemeComponentPrefixIfPresent() -> String? {
        if let rangeOfDelimiter = range(of: "://"),
           self[startIndex].isLetter,
           self[..<rangeOfDelimiter.lowerBound].allSatisfy(\.isAllowedInURLScheme)
        {
            defer { self.removeSubrange(..<rangeOfDelimiter.upperBound) }

            return String(self[..<rangeOfDelimiter.lowerBound])
        }

        return nil
    }

    @discardableResult
    fileprivate mutating func dropUserinfoSubcomponentPrefixIfPresent() -> (user: String, password: String?)? {
        if let indexOfAtSign = firstIndex(of: "@"),
           let indexOfFirstPathComponent = firstIndex(where: isSeparator),
           indexOfAtSign < indexOfFirstPathComponent
        {
            defer { self.removeSubrange(...indexOfAtSign) }

            let userinfo = self[..<indexOfAtSign]
            var components = userinfo.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard components.count > 0 else { return nil }
            let user = String(components.removeFirst())
            let password = components.last.map(String.init)

            return (user, password)
        }

        return nil
    }

    @discardableResult
    fileprivate mutating func removePortComponentIfPresent() -> Bool {
        if let indexOfFirstPathComponent = firstIndex(where: isSeparator),
           let startIndexOfPort = firstIndex(of: ":"),
           startIndexOfPort < endIndex,
           let endIndexOfPort = self[index(after: startIndexOfPort)...].lastIndex(where: { $0.isDigit }),
           endIndexOfPort <= indexOfFirstPathComponent
        {
            self.removeSubrange(startIndexOfPort ... endIndexOfPort)
            return true
        }

        return false
    }

    @discardableResult
    fileprivate mutating func removeFragmentComponentIfPresent() -> Bool {
        if let index = firstIndex(of: "#") {
            self.removeSubrange(index...)
        }

        return false
    }

    @discardableResult
    fileprivate mutating func removeQueryComponentIfPresent() -> Bool {
        if let index = firstIndex(of: "?") {
            self.removeSubrange(index...)
        }

        return false
    }

    @discardableResult
    fileprivate mutating func replaceFirstOccurrenceIfPresent<T: StringProtocol, U: StringProtocol>(
        of string: T,
        before index: Index? = nil,
        with replacement: U
    ) -> Bool {
        guard let range = range(of: string) else { return false }

        if let index, range.lowerBound >= index {
            return false
        }

        self.replaceSubrange(range, with: replacement)
        return true
    }
}
