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

public import Basics
public import PackageModel

/// A fully resolved package. Contains resolved modules, products and dependencies of the package.
public struct ResolvedPackage {
    // The identity of the package.
    public var identity: PackageIdentity {
        return self.underlying.identity
    }

    /// The manifest describing the package.
    public var manifest: Manifest {
        return self.underlying.manifest
    }

    /// The local path of the package.
    public var path: AbsolutePath {
        return self.underlying.path
    }

    /// The underlying package reference.
    public let underlying: Package

    /// The modules contained in the package.
    public let modules: IdentifiableSet<ResolvedModule>

    /// The products produced by the package.
    public let products: [ResolvedProduct]

    /// The enabled traits of this package.
    public let enabledTraits: Set<String>?

    /// The dependencies of the package.
    public let dependencies: [PackageIdentity]

    /// The default localization for resources.
    public let defaultLocalization: String?

    /// The list of platforms that are supported by this package.
    public let supportedPlatforms: [SupportedPlatform]

    /// If the given package's source is a registry release, this provides additional metadata and signature information.
    public let registryMetadata: RegistryReleaseMetadata?

    @_spi(SwiftPMInternal)
    public let platformVersionProvider: PlatformVersionProvider

    public init(
        underlying: Package,
        defaultLocalization: String?,
        supportedPlatforms: [SupportedPlatform],
        dependencies: [PackageIdentity],
        enabledTraits: Set<String>?,
        modules: IdentifiableSet<ResolvedModule>,
        products: [ResolvedProduct],
        registryMetadata: RegistryReleaseMetadata?,
        platformVersionProvider: PlatformVersionProvider
    ) {
        self.underlying = underlying
        self.products = products
        self.modules = modules
        self.dependencies = dependencies
        self.defaultLocalization = defaultLocalization
        self.supportedPlatforms = supportedPlatforms
        self.registryMetadata = registryMetadata
        self.platformVersionProvider = platformVersionProvider
        self.enabledTraits = enabledTraits
    }

    public func getSupportedPlatform(for platform: Platform, usingXCTest: Bool) -> SupportedPlatform {
        self.platformVersionProvider.getDerived(
            declared: self.supportedPlatforms,
            for: platform,
            usingXCTest: usingXCTest
        )
    }
}

extension ResolvedPackage: CustomStringConvertible {
    public var description: String {
        return "<ResolvedPackage: \(self.identity)>"
    }
}

extension ResolvedPackage: Identifiable {
    public var id: PackageIdentity { self.underlying.identity }
}

extension ResolvedPackage: Equatable {
    public static func == (lhs: ResolvedPackage, rhs: ResolvedPackage) -> Bool {
        return lhs.id == rhs.id
    }
}

extension ResolvedPackage: Comparable {
    public static func < (lhs: ResolvedPackage, rhs: ResolvedPackage) -> Bool {
        return lhs.id < rhs.id
    }
}

@available(*, unavailable, message: "Use `Identifiable` conformance or `IdentifiableSet` instead")
extension ResolvedPackage: Hashable {}

extension ResolvedPackage {
    /// A description of the package for build systems that keep what they generate from the package graph between
    /// builds, so they can tell when they have to generate it again.
    ///
    /// It covers the package's manifest, enabled traits and resolved dependencies, and the structure of its modules and
    /// products. Keep it up to date when adding properties to `ResolvedPackage` that don't come from the manifest.
    package var structureSnapshot: StructureSnapshot {
        StructureSnapshot(self)
    }

    package struct StructureSnapshot: Encodable {
        let identity: String
        let path: AbsolutePath
        let manifest: Manifest
        let enabledTraits: [String]?
        let dependencies: [String]
        let modules: [ResolvedModule.StructureSnapshot]
        let products: [ResolvedProduct.StructureSnapshot]

        fileprivate init(_ package: ResolvedPackage) {
            self.identity = package.identity.description
            self.path = package.path
            self.manifest = package.manifest
            self.enabledTraits = package.enabledTraits?.sorted()
            self.dependencies = package.dependencies.map(\.description).sorted()
            self.modules = package.modules.sorted { $0.name < $1.name }.map(\.structureSnapshot)
            self.products = package.products.sorted { $0.name < $1.name }.map(\.structureSnapshot)
        }
    }
}
