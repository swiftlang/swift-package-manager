//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import Foundation

// TODO: refactor this when adding registry support
public protocol IdentityResolver {
    func resolveIdentity(for packageKind: PackageReference.Kind) throws -> PackageIdentity
    // `resolveIdentity(for: SourceControlURL)` and `resolveIdentity(for: AbsolutePath)` now live as nested functions
    // inside `resolveIdentity(for: PackageReference.Kind)`, where the kind is known.
    // func resolveIdentity(for url: SourceControlURL) throws -> PackageIdentity
    // func resolveIdentity(for path: AbsolutePath) throws -> PackageIdentity
    func mappedLocation(for location: String) -> String
    func mappedIdentity(for identity: PackageIdentity) throws -> PackageIdentity
}

public struct DefaultIdentityResolver: IdentityResolver {
    let locationMapper: (String) -> String
    let identityMapper: (PackageIdentity) throws -> PackageIdentity

    public init(
        locationMapper: @escaping (String) -> String = { $0 },
        identityMapper: @escaping (PackageIdentity) throws -> PackageIdentity = { $0 }
    ) {
        self.locationMapper = locationMapper
        self.identityMapper = identityMapper
    }

    public func resolveIdentity(for packageKind: PackageReference.Kind) throws -> PackageIdentity {
        // The former `resolveIdentity(for: SourceControlURL)`. A source control URL that a mirror maps to a local
        // path is local source control; otherwise it is remote.
        func resolve(url: SourceControlURL) -> PackageIdentity {
            let location = self.mappedLocation(for: url.absoluteString)
            if let path = try? AbsolutePath(validating: location) {
                return PackageIdentity(localSourceControl: path)
            } else {
                return PackageIdentity(remoteSourceControl: SourceControlURL(location))
            }
        }

        // The former `resolveIdentity(for: AbsolutePath)`. The switch below knows the kind of the package, so it
        // supplies the typed initializer to use if the mapped location is still a path. If a mirror turned the path
        // into a URL, it is remote source control.
        func resolve(path: AbsolutePath, as makeIdentity: (AbsolutePath) -> PackageIdentity) -> PackageIdentity {
            let location = self.mappedLocation(for: path.pathString)
            if let mappedPath = try? AbsolutePath(validating: location) {
                return makeIdentity(mappedPath)
            } else {
                return PackageIdentity(remoteSourceControl: SourceControlURL(location))
            }
        }

        switch packageKind {
        case .root(let path):
            return resolve(path: path, as: { PackageIdentity(root: $0) })
        case .fileSystem(let path):
            return resolve(path: path, as: { PackageIdentity(fileSystem: $0) })
        case .localSourceControl(let path):
            return resolve(path: path, as: { PackageIdentity(localSourceControl: $0) })
        case .remoteSourceControl(let url):
            return resolve(url: url)
        case .registry(let identity):
            return PackageIdentity(registry: identity)
        }
    }

    public func mappedLocation(for location: String) -> String {
        self.locationMapper(location)
    }

    public func mappedIdentity(for identity: PackageIdentity) throws -> PackageIdentity {
        try self.identityMapper(identity)
    }
}
