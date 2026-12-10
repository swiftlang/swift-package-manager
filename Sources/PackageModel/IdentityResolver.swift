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
    /// The effective identity of a package once mirrors are applied.
    ///
    /// - An identity that carries a kind (and so a location) has its location mapped through the mirrors and the
    ///   identity rebuilt from the mapped location.
    /// - A name-only identity (no kind), such as a `.product(package:)` name, is mapped by name.
    func resolveIdentity(for identity: PackageIdentity) throws -> PackageIdentity
    func mappedLocation(for location: String) -> String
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

    public func resolveIdentity(for identity: PackageIdentity) throws -> PackageIdentity {
        guard let kind = identity.kind else {
            // A name-only identity (e.g. a `.product(package:)` name) has no location to map,
            // so it is mapped by name through the mirrors' identity index.
            return try self.identityMapper(identity)
        }

        func resolve(url: SourceControlURL) -> PackageIdentity {
            let location = self.mappedLocation(for: url.absoluteString)
            if let path = try? AbsolutePath(validating: location) {
                return PackageIdentity(localSourceControl: path)
            } else {
                return PackageIdentity(remoteSourceControl: SourceControlURL(location))
            }
        }

        func resolve(path: AbsolutePath, as makeIdentity: (AbsolutePath) -> PackageIdentity) -> PackageIdentity {
            let location = self.mappedLocation(for: path.pathString)
            if let mappedPath = try? AbsolutePath(validating: location) {
                return makeIdentity(mappedPath)
            } else {
                return PackageIdentity(remoteSourceControl: SourceControlURL(location))
            }
        }

        switch kind {
        case .root(let path):
            return resolve(path: path, as: { PackageIdentity(root: $0) })
        case .fileSystem(let path):
            return resolve(path: path, as: { PackageIdentity(fileSystem: $0) })
        case .localSourceControl(let path):
            return resolve(path: path, as: { PackageIdentity(localSourceControl: $0) })
        case .remoteSourceControl(let url):
            return resolve(url: url)
        case .registry:
            return identity
        }
    }

    public func mappedLocation(for location: String) -> String {
        self.locationMapper(location)
    }
}
