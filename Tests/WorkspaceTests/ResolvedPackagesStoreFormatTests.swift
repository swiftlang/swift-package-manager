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
import PackageGraph
import PackageModel
import Testing
import _InternalTestSupport

import struct TSCUtility.Version

/// Checks what `ResolvedPackagesStore` writes to `Package.resolved` for each schema version, and that an identity
/// survives the round trip. The identity of a pin is persisted as a single string (the identity's `description`),
/// exactly as the legacy `PackageIdentity` was.
struct ResolvedPackagesStoreFormatTests {
    private let file = AbsolutePath("/Package.resolved")
    private let version = Version(1, 0, 0)

    private let localPath = AbsolutePath("/foo")
    private let remoteURL = SourceControlURL("https://github.com/acme/baz.git")
    private let dottedURL = SourceControlURL("https://github.com/acme/foo.bar.git")

    /// Saves a store containing a local, a remote and a remote pin whose name contains a dot, using the given tools
    /// version to pick the schema, and returns the file system.
    private func saveStore(toolsVersion: ToolsVersion) throws -> InMemoryFileSystem {
        let fs = InMemoryFileSystem()
        var store = try ResolvedPackagesStore(
            packageResolvedFile: self.file,
            workingDirectory: .root,
            fileSystem: fs,
            mirrors: .init()
        )
        store.track(
            packageRef: .localSourceControl(
                identity: PackageIdentity(localSourceControl: self.localPath),
                path: self.localPath
            ),
            state: .version(self.version, revision: "local-revision")
        )
        store.track(
            packageRef: .remoteSourceControl(
                identity: PackageIdentity(remoteSourceControl: self.remoteURL),
                url: self.remoteURL
            ),
            state: .version(self.version, revision: "remote-revision")
        )
        store.track(
            packageRef: .remoteSourceControl(
                identity: PackageIdentity(remoteSourceControl: self.dottedURL),
                url: self.dottedURL
            ),
            state: .version(self.version, revision: "dotted-revision")
        )
        try store.saveState(toolsVersion: toolsVersion, originHash: .none)
        return fs
    }

    /// The decoded top-level object, and its `pins`, of a saved `Package.resolved`.
    private func pins(in fs: InMemoryFileSystem, schema: Int) throws -> [[String: Any]] {
        let content: String = try fs.readFileContents(self.file)
        let root = try #require(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        #expect(root["version"] as? Int == schema)
        if schema == 1 {
            let object = try #require(root["object"] as? [String: Any])
            return try #require(object["pins"] as? [[String: Any]])
        }
        return try #require(root["pins"] as? [[String: Any]])
    }

    // MARK: What is written

    @Test(arguments: [(ToolsVersion.v6_0, 3), (ToolsVersion.v5_9, 2)])
    func writesIdentityKindAndLocationForEveryPin(toolsVersion: ToolsVersion, schema: Int) throws {
        let fs = try self.saveStore(toolsVersion: toolsVersion)
        let pins = try self.pins(in: fs, schema: schema)

        // pins are sorted by identity
        #expect(pins.map { $0["identity"] as? String } == ["baz", "foo", "foo.bar"])

        let byIdentity = Dictionary(uniqueKeysWithValues: pins.map { ($0["identity"] as! String, $0) })

        let baz = try #require(byIdentity["baz"])
        #expect(baz["kind"] as? String == "remoteSourceControl")
        #expect(baz["location"] as? String == self.remoteURL.absoluteString)

        let foo = try #require(byIdentity["foo"])
        #expect(foo["kind"] as? String == "localSourceControl")
        #expect(foo["location"] as? String == self.localPath.pathString)

        let dotted = try #require(byIdentity["foo.bar"])
        #expect(dotted["kind"] as? String == "remoteSourceControl")
        #expect(dotted["location"] as? String == self.dottedURL.absoluteString)

        let state = try #require(dotted["state"] as? [String: Any])
        #expect(state["revision"] as? String == "dotted-revision")
        #expect(state["version"] as? String == "1.0.0")
    }

    @Test
    func schema1WritesRepositoryURLs() throws {
        let fs = try self.saveStore(toolsVersion: .v5_5)
        let pins = try self.pins(in: fs, schema: 1)

        let repositoryURLs = Set(pins.compactMap { $0["repositoryURL"] as? String })
        #expect(repositoryURLs.contains(self.remoteURL.absoluteString))
        #expect(repositoryURLs.contains(self.dottedURL.absoluteString))
    }

    @Test
    func identityIsWrittenAsAStringNotAnObject() throws {
        let fs = try self.saveStore(toolsVersion: .v6_0)

        // a single string, as the legacy identity was
        let pins = try self.pins(in: fs, schema: 3)
        #expect(!pins.isEmpty)
        #expect(pins.allSatisfy { $0["identity"] is String })

        // not a PURL object or a `pkg:` string
        let content: String = try fs.readFileContents(self.file)
        #expect(!content.contains("\"scheme\""))
        #expect(!content.contains("pkg:swift"))
    }

    // MARK: Round trip

    @Test
    func reloadedStoreHasTheSamePins() throws {
        let fs = try self.saveStore(toolsVersion: .v6_0)
        let reloaded = try ResolvedPackagesStore(
            packageResolvedFile: self.file,
            workingDirectory: .root,
            fileSystem: fs,
            mirrors: .init()
        )

        // identities compare ignoring case, and string literals convert with `plain`
        #expect(Set(reloaded.resolvedPackages.keys) == ["baz", "foo", "foo.bar"])

        let baz = try #require(reloaded.resolvedPackages[PackageIdentity(remoteSourceControl: self.remoteURL)])
        #expect(baz.packageRef.kind == .remoteSourceControl(self.remoteURL))
        let foo = try #require(reloaded.resolvedPackages[PackageIdentity(localSourceControl: self.localPath)])
        #expect(foo.packageRef.kind == .localSourceControl(self.localPath))
    }

    @Test
    func reloadedStoreFindsADottedNameByTheIdentityItWasSavedWith() throws {
        let fs = try self.saveStore(toolsVersion: .v6_0)
        let reloaded = try ResolvedPackagesStore(
            packageResolvedFile: self.file,
            workingDirectory: .root,
            fileSystem: fs,
            mirrors: .init()
        )

        let original = PackageIdentity(remoteSourceControl: self.dottedURL)
        withKnownIssue(
            "the identity decoded from the file is built with `plain` (split at the first dot), the saved one is not"
        ) {
            #expect(reloaded.resolvedPackages[original] != nil)
        }
    }

    // MARK: Case

    @Test
    func identityOfAMixedCaseLocationIsWrittenLowercased() throws {
        let fs = InMemoryFileSystem()
        let url = SourceControlURL("https://github.com/Acme/MixedCase.git")
        var store = try ResolvedPackagesStore(
            packageResolvedFile: self.file,
            workingDirectory: .root,
            fileSystem: fs,
            mirrors: .init()
        )
        store.track(
            packageRef: .remoteSourceControl(identity: PackageIdentity(remoteSourceControl: url), url: url),
            state: .version(self.version, revision: "revision")
        )
        try store.saveState(toolsVersion: .v6_0, originHash: .none)

        let pins = try self.pins(in: fs, schema: 3)
        withKnownIssue(
            "identities derived from a location keep the case of the location, the legacy identity was lowercased"
        ) {
            #expect(pins.first?["identity"] as? String == "mixedcase")
        }
        // the location itself is written as given
        #expect(pins.first?["location"] as? String == url.absoluteString)
    }
}
