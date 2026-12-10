//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2017 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import Dispatch
import PackageModel
import PackageLoading
import PackageGraph

import func XCTest.XCTFail

import struct TSCUtility.Version

public enum MockManifestLoaderError: Swift.Error {
    case unknownRequest(String)
}

/// A mock manifest loader implementation.
///
/// This implementation takes a canned set of manifests for known URLs and
/// versions and exposes them via the `ManifestLoaderProtocol`, for use in
/// testing higher-level clients which use manifests, but don't require testing
/// the loading logic itself.
///
/// This implementation will throw an error if a request to load an unknown
/// manifest is made.
public final class MockManifestLoader: ManifestLoaderProtocol {
    public struct Key: Hashable {
        public let url: String
        public let version: Version?

        public init(url: String, version: Version? = nil) {
            self.url = url
            self.version = version
        }
    }

    public let manifests: ThreadSafeKeyValueStore<Key, Manifest>

    public init(manifests: [Key: Manifest]) {
        self.manifests = ThreadSafeKeyValueStore<Key, Manifest>(manifests)
    }

    public func load(
        manifestPath: AbsolutePath,
        manifestToolsVersion: ToolsVersion,
        packageIdentity: PackageIdentity,
        packageKind: PackageIdentity.Kind,
        packageLocation: String,
        packageVersion: (version: Version?, revision: String?)?,
        identityResolver: IdentityResolver,
        dependencyMapper: DependencyMapper,
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope,
        delegateQueue: DispatchQueue
    ) async throws -> Manifest {
        let key = Key(url: packageLocation, version: packageVersion?.version)
        if let result = self.manifests[key] {
            return result
        } else {
            throw MockManifestLoaderError.unknownRequest("\(key)")
        }
    }

    public func resetCache(observabilityScope: ObservabilityScope) async {}
    public func purgeCache(observabilityScope: ObservabilityScope) async {}
}

/// A `ManifestLoaderDelegate` that owns the dispatch queue on which it expects to receive
/// callbacks.
public protocol TestManifestLoaderDelegate: ManifestLoaderDelegate {
    var queue: DispatchQueue { get }
}

extension ManifestLoader {
    /// Returns the delegate's queue if it provides one, falling back to `.sharedConcurrent`.
    fileprivate var resolvedDelegateQueue: DispatchQueue {
        (self.delegate as? TestManifestLoaderDelegate)?.queue ?? .sharedConcurrent
    }

    public func load(
        manifestPath: AbsolutePath,
        packageKind: PackageIdentity.Kind,
        toolsVersion manifestToolsVersion: ToolsVersion,
        identityResolver: IdentityResolver = DefaultIdentityResolver(),
        dependencyMapper: DependencyMapper? = .none,
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope
    ) async throws -> Manifest{
        let packageIdentity: PackageIdentity
        let packageLocation: String
        switch packageKind {
        case .root(let path):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(root: path))
            packageLocation = path.pathString
        case .fileSystem(let path):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(fileSystem: path))
            packageLocation = path.pathString
        case .localSourceControl(let path):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(localSourceControl: path))
            packageLocation = path.pathString
        case .remoteSourceControl(let url):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(remoteSourceControl: url))
            packageLocation = url.absoluteString
        case .registry:
            // A registry package's identity is not recoverable from its kind alone.
            throw InternalError("cannot derive a registry package's identity from its kind; use `load(...packageIdentity:packageKind:...)` instead")
        }
        return try await self.load(
            manifestPath: manifestPath,
            manifestToolsVersion: manifestToolsVersion,
            packageIdentity: packageIdentity,
            packageKind: packageKind,
            packageLocation: packageLocation,
            packageVersion: nil,
            identityResolver: identityResolver,
            dependencyMapper: dependencyMapper ?? DefaultDependencyMapper(identityResolver: identityResolver),
            fileSystem: fileSystem,
            observabilityScope: observabilityScope,
            delegateQueue: self.resolvedDelegateQueue
        )
    }
}

extension ManifestLoader {
    public func load(
        packagePath: AbsolutePath,
        packageKind: PackageIdentity.Kind,
        currentToolsVersion: ToolsVersion,
        identityResolver: IdentityResolver = DefaultIdentityResolver(),
        dependencyMapper: DependencyMapper? = .none,
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope
    ) async throws -> Manifest {
        let packageIdentity: PackageIdentity
        let packageLocation: String
        switch packageKind {
        case .root(let path):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(root: path))
            packageLocation = path.pathString
        case .fileSystem(let path):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(fileSystem: path))
            packageLocation = path.pathString
        case .localSourceControl(let path):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(localSourceControl: path))
            packageLocation = path.pathString
        case .remoteSourceControl(let url):
            packageIdentity = try identityResolver.resolveIdentity(for: PackageIdentity(remoteSourceControl: url))
            packageLocation = url.absoluteString
        case .registry:
            // A registry package's identity is not recoverable from its kind alone.
            throw InternalError("cannot derive a registry package's identity from its kind; use `load(...packageIdentity:packageKind:...)` instead")
        }
        return try await self.load(
            packagePath: packagePath,
            packageIdentity: packageIdentity,
            packageKind: packageKind,
            packageLocation: packageLocation,
            packageVersion: nil,
            currentToolsVersion: currentToolsVersion,
            identityResolver: identityResolver,
            dependencyMapper: dependencyMapper ?? DefaultDependencyMapper(identityResolver: identityResolver),
            fileSystem: fileSystem,
            observabilityScope: observabilityScope,
            delegateQueue: self.resolvedDelegateQueue
        )
    }
}
