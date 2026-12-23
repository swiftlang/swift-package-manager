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

import struct TSCBasic.ByteString

/// A digest of everything a PIF is generated from, which names the PIF in the `PIFCache`.
///
/// Generating the PIF runs every build tool plugin, so doing it for every build is expensive, and a command plugin
/// that requests several builds would pay for it on each request. A build computes the key before generating the PIF,
/// and loads the cached PIF with that key instead if there's one.
///
/// The key covers:
/// - the package graph loaded for the build (see `ResolvedPackage.StructureSnapshot`). Changes to the package
///   structure, the enabled traits or the resolved dependencies show up here.
/// - the state of the source files of plugins in the graph, since build tool plugins run while generating the PIF.
/// - the parameters given to PIF generation (see `PIFRelevantBuildParameters` and `PIFBuilderParameters.Keyed`).
/// - the environment variables that PIF generation reads (see `environmentVariables`) and the SwiftPM version.
///
/// Like the native build system's cached build manifest, it doesn't cover files that build tool plugins read on their
/// own, outside of the package model they're given. PIFs generated while running prebuild commands are never cached,
/// because prebuild commands have to run before every build (see `SwiftBuildSystem.writePIF`).
struct PIFCacheKey: Equatable {
    /// Bump to invalidate the keys of PIFs cached by earlier versions when what goes into the key changes.
    private static let formatVersion = 1

    let digest: String

    /// Creates a key with the given digest, for testing.
    init(digest: String) {
        self.digest = digest
    }

    /// The environment variables that PIF generation reads, which are the only ones in the key.
    ///
    /// - `PATH` goes into the environment of the commands that build tool plugins create.
    /// - `PKG_CONFIG_PATH` and `PKG_CONFIG_SYSROOT_DIR` decide the flags that pkg-config gives system library targets.
    ///
    /// The rest of the environment doesn't affect the PIF. CI systems set variables that differ in every job or step,
    /// such as a job ID, so keying on the whole environment would stop builds in different jobs or steps from sharing a
    /// cached PIF. Build tool plugins inherit the whole environment, so like files that a plugin reads on its own, other
    /// variables that a plugin reads aren't covered.
    static let environmentVariables: [EnvironmentKey] = [.path, "PKG_CONFIG_PATH", "PKG_CONFIG_SYSROOT_DIR"]

    fileprivate init(
        graph: ModulesGraph,
        builderParameters: PIFBuilderParameters,
        buildParameters: PIFRelevantBuildParameters,
        environment: Environment,
        fileSystem: any FileSystem
    ) async throws {
        let components = Components(
            formatVersion: Self.formatVersion,
            swiftPMVersion: SwiftVersion.current.completeDisplayString,
            buildParameters: buildParameters,
            builderParameters: builderParameters.keyed,
            environment: Self.environmentVariables.reduce(into: [:]) { variables, key in
                variables[key.rawValue] = environment[key]
            },
            packages: graph.packages
                .sorted { $0.identity.description < $1.identity.description }
                .map(\.structureSnapshot),
            pluginSourceStates: await Self.pluginSourceStates(in: graph, fileSystem: fileSystem)
        )
        let encoder = JSONEncoder.makeWithDefaults(prettified: false)
        encoder.outputFormatting.insert(.sortedKeys)
        self.digest = ByteString(try encoder.encode(components)).sha256Checksum
    }

    /// The size and modification time of each source file of each plugin in the graph. Build tool plugins are
    /// compiled and run while generating the PIF, so editing one changes what goes into it.
    ///
    /// The files are examined in parallel, so that packages with many plugins don't make every build wait on them one
    /// at a time.
    private static func pluginSourceStates(
        in graph: ModulesGraph,
        fileSystem: any FileSystem
    ) async -> [String: String] {
        let paths = graph.allModules
            .filter { $0.underlying is PluginModule }
            .flatMap(\.sources.paths)
        return await withTaskGroup(of: (path: String, state: String).self) { group in
            for path in paths {
                group.addTask {
                    guard let info = try? fileSystem.getFileInfo(path) else {
                        return (path.pathString, "missing")
                    }
                    return (path.pathString, "\(info.size) \(info.modTime.timeIntervalSince1970)")
                }
            }
            var states: [String: String] = [:]
            for await (path, state) in group {
                states[path] = state
            }
            return states
        }
    }

    private struct Components: Encodable {
        let formatVersion: Int
        let swiftPMVersion: String
        let buildParameters: PIFRelevantBuildParameters
        let builderParameters: PIFBuilderParameters.Keyed
        let environment: [String: String]
        let packages: [ResolvedPackage.StructureSnapshot]
        let pluginSourceStates: [String: String]
    }
}

extension PIFBuilder {
    /// The cache key of the PIF that `generatePIF` generates for `buildParameters` in `environment`.
    func cacheKey(
        buildParameters: PIFRelevantBuildParameters,
        environment: Environment = .current
    ) async throws -> PIFCacheKey {
        try await PIFCacheKey(
            graph: self.graph,
            builderParameters: self.parameters,
            buildParameters: buildParameters,
            environment: environment,
            fileSystem: self.fileSystem
        )
    }
}

/// The PIFs generated by earlier builds, kept on disk as `manifest-<key>.pif` files named after their `PIFCacheKey`.
///
/// A cached PIF is never modified: a PIF generated from different inputs has a different key, so it goes in a new
/// file. The cache keeps the `maximumEntryCount` most recently used PIFs, and removes the others whenever it stores a
/// new one.
struct PIFCache {
    /// The number of PIFs the cache keeps.
    static let maximumEntryCount = 8

    private static let fileNamePrefix = "manifest-"
    private static let fileNameSuffix = ".pif"

    /// The directory the cached PIFs are in.
    let directory: AbsolutePath

    let fileSystem: any FileSystem

    /// The path of the PIF cached with `key`, whether or not there is one.
    func path(for key: PIFCacheKey) -> AbsolutePath {
        self.directory.appending(component: Self.fileNamePrefix + key.digest + Self.fileNameSuffix)
    }

    /// Returns the path of the PIF cached with `key`, if there's one, and marks it as the most recently used.
    func lookUp(_ key: PIFCacheKey) -> AbsolutePath? {
        let path = self.path(for: key)
        guard self.fileSystem.isFile(path) else {
            return nil
        }
        self.markAsRecentlyUsed(path)
        return path
    }

    /// Caches `pif` with `key`, removes the least recently used PIFs beyond `maximumEntryCount`, and returns the path
    /// of the cached PIF.
    func store(_ pif: String, for key: PIFCacheKey) throws -> AbsolutePath {
        let path = self.path(for: key)
        try self.fileSystem.createDirectory(self.directory, recursive: true)
        // Written atomically, because a PIF with this key that's in the cache at all is assumed to be complete.
        try self.fileSystem.writeFileContents(path, bytes: ByteString(encodingAsUTF8: pif), atomically: true)
        try self.removeLeastRecentlyUsed(keeping: path)
        return path
    }

    /// Removes the least recently used PIFs beyond `maximumEntryCount`, never `pathToKeep`.
    func removeLeastRecentlyUsed(keeping pathToKeep: AbsolutePath? = nil) throws {
        let entries = try self.fileSystem.getDirectoryContents(self.directory)
            .filter { $0.hasPrefix(Self.fileNamePrefix) && $0.hasSuffix(Self.fileNameSuffix) }
            .map { self.directory.appending(component: $0) }
            .filter { $0 != pathToKeep && self.fileSystem.isFile($0) }
            .map { (path: $0, lastUsed: (try? self.fileSystem.getFileInfo($0))?.modTime ?? .distantPast) }
            // Most recently used first, and in a stable order when they were last used at the same time.
            .sorted { ($0.lastUsed, $0.path.pathString) > ($1.lastUsed, $1.path.pathString) }

        let remainingCount = Self.maximumEntryCount - (pathToKeep == nil ? 0 : 1)
        for entry in entries.dropFirst(max(remainingCount, 0)) {
            try self.fileSystem.removeFileTree(entry.path)
        }
    }

    /// Updates the modification time of the cached PIF at `path`, which is when it was last used.
    private func markAsRecentlyUsed(_ path: AbsolutePath) {
        // `FileSystem` has no way to set a modification time, and Swift Build reads the PIF from the local file system
        // anyway. Failing to update it only makes the PIF more likely to be removed from the cache.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.pathString)
    }
}
