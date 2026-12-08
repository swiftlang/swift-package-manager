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
import SPMBuildCore

import struct TSCBasic.ByteString
import struct TSCBasic.FileInfo

/// A signature of everything a PIF is generated from, used to skip generating the PIF again when none of it has
/// changed.
///
/// Generating the PIF runs every build tool plugin, so doing it for every build is expensive, and a command plugin
/// that requests several builds would pay for it on each request. A build computes the signature before generating
/// the PIF and compares it with the one recorded next to the PIF on disk when that PIF was generated.
///
/// This plays the role for Swift Build that `PackageStructureCommand`'s signature plays for the native build system.
/// It's a signature of the PIF's inputs, not of the PIF itself, so it's unrelated to the `signature` of PIF objects.
///
/// The signature covers:
/// - the package graph loaded for the build: each package's manifest, enabled traits, products, and each module's
///   files and dependencies. Changes to the package structure, the enabled traits or the resolved dependencies show
///   up here.
/// - the state of the source files of plugins in the graph, since build tool plugin output goes into the PIF.
/// - the build parameters, the plugin configuration and the environment.
///
/// Like the native build system's cached build manifest, it doesn't cover files that build tool plugins read on their
/// own, outside of the package model they're given. PIFs generated while running prebuild commands are never reused,
/// because prebuild commands have to run before every build (see `SwiftBuildSystem.writePIF`).
struct PIFInputsSignature: Equatable {
    /// Bump to invalidate signatures recorded by earlier versions when what goes into them changes.
    private static let formatVersion = 1

    let digest: String

    init(
        graph: ModulesGraph,
        buildParameters: BuildParameters,
        hostBuildParameters: BuildParameters,
        pluginConfiguration: PluginConfiguration,
        fileSystem: any FileSystem
    ) throws {
        let snapshot = Snapshot(
            formatVersion: Self.formatVersion,
            swiftPMVersion: SwiftVersion.current.completeDisplayString,
            buildParameters: Self.normalize(buildParameters),
            hostBuildParameters: Self.normalize(hostBuildParameters),
            pluginWorkDirectory: pluginConfiguration.workDirectory,
            pluginSandboxDisabled: pluginConfiguration.disableSandbox,
            environment: Environment.current,
            packages: graph.packages
                .sorted { $0.identity.description < $1.identity.description }
                .map(PackageSnapshot.init),
            pluginSourceStates: Self.pluginSourceStates(in: graph, fileSystem: fileSystem)
        )
        let encoder = JSONEncoder.makeWithDefaults(prettified: false)
        encoder.outputFormatting.insert(.sortedKeys)
        self.digest = ByteString(try encoder.encode(snapshot)).sha256Checksum
    }

    private init(digest: String) {
        self.digest = digest
    }

    /// Where the inputs signature of the PIF at `pifPath` is recorded.
    static func recordPath(forPIFAt pifPath: AbsolutePath) -> AbsolutePath {
        pifPath.parentDirectory.appending(component: pifPath.basename + ".inputs-signature")
    }

    /// The inputs signature recorded for the PIF at `pifPath`, if there's one.
    static func recorded(forPIFAt pifPath: AbsolutePath, fileSystem: any FileSystem) -> Self? {
        guard let contents: String = try? fileSystem.readFileContents(self.recordPath(forPIFAt: pifPath)) else {
            return nil
        }
        let digest = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        return digest.isEmpty ? nil : Self(digest: digest)
    }

    /// Records this signature for the PIF at `pifPath`.
    func record(forPIFAt pifPath: AbsolutePath, fileSystem: any FileSystem) throws {
        try fileSystem.writeFileContents(Self.recordPath(forPIFAt: pifPath), string: self.digest + "\n")
    }

    /// Removes the inputs signature recorded for the PIF at `pifPath`, if there's one.
    static func removeRecord(forPIFAt pifPath: AbsolutePath, fileSystem: any FileSystem) throws {
        let recordPath = self.recordPath(forPIFAt: pifPath)
        if fileSystem.exists(recordPath) {
            try fileSystem.removeFileTree(recordPath)
        }
    }

    /// Resets build parameters that don't affect the PIF, so changing them (for instance, building with or without
    /// `--verbose`) doesn't cause the PIF to be generated again.
    private static func normalize(_ parameters: BuildParameters) -> BuildParameters {
        var parameters = parameters
        parameters.outputParameters.isColorized = false
        parameters.outputParameters.isVerbose = false
        parameters.outputParameters.enableTaskBacktraces = false
        parameters.outputParameters.traceEventsFilePath = nil
        parameters.workers = 1
        return parameters
    }

    /// The size and modification time of each source file of each plugin in the graph. Build tool plugins are
    /// compiled and run while generating the PIF, so editing one changes what goes into it.
    private static func pluginSourceStates(in graph: ModulesGraph, fileSystem: any FileSystem) -> [String: String] {
        var states: [String: String] = [:]
        for module in graph.allModules where module.underlying is PluginModule {
            for path in module.sources.paths {
                if let info = try? fileSystem.getFileInfo(path) {
                    states[path.pathString] = "\(info.size) \(info.modTime.timeIntervalSince1970)"
                } else {
                    states[path.pathString] = "missing"
                }
            }
        }
        return states
    }
}

private struct Snapshot: Encodable {
    var formatVersion: Int
    var swiftPMVersion: String
    var buildParameters: BuildParameters
    var hostBuildParameters: BuildParameters
    var pluginWorkDirectory: AbsolutePath
    var pluginSandboxDisabled: Bool
    var environment: Environment
    var packages: [PackageSnapshot]
    var pluginSourceStates: [String: String]
}

private struct PackageSnapshot: Encodable {
    var identity: String
    var path: AbsolutePath
    var manifest: Manifest
    var enabledTraits: [String]?
    var modules: [ModuleSnapshot]
    var products: [ProductSnapshot]

    init(_ package: ResolvedPackage) {
        self.identity = package.identity.description
        self.path = package.path
        self.manifest = package.manifest
        self.enabledTraits = package.enabledTraits?.sorted()
        self.modules = package.modules.sorted { $0.name < $1.name }.map(ModuleSnapshot.init)
        self.products = package.products.sorted { $0.name < $1.name }.map(ProductSnapshot.init)
    }
}

/// The parts of a module that come from its files on disk or from resolving the graph, rather than from its
/// package's manifest.
private struct ModuleSnapshot: Encodable {
    var name: String
    var type: String
    var path: AbsolutePath
    var sourcesRoot: AbsolutePath
    var sources: [AbsolutePath]
    var resources: [String]
    var ignored: [AbsolutePath]
    var others: [AbsolutePath]
    var clangModuleInfo: ClangModuleInfo?
    var moduleAliases: [String: String]?
    var dependencies: [String]

    init(_ module: ResolvedModule) {
        let underlying = module.underlying
        self.name = module.name
        self.type = String(describing: underlying.type)
        self.path = underlying.path
        self.sourcesRoot = underlying.sources.root
        self.sources = underlying.sources.paths.sorted()
        self.resources = underlying.resources.map { "\($0.rule) \($0.path)" }.sorted()
        self.ignored = underlying.ignored.sorted()
        self.others = underlying.others.sorted()
        self.clangModuleInfo = (underlying as? ClangModule)?.clangModuleInfo
            ?? (underlying as? SwiftModule)?.clangModuleInfo
        self.moduleAliases = underlying.moduleAliases
        self.dependencies = module.dependencies.map { dependency in
            switch dependency {
            case .module(let module, let conditions):
                "module \(module.packageIdentity) \(module.name) \(conditions)"
            case .product(let product, let conditions):
                "product \(product.packageIdentity) \(product.name) \(conditions)"
            }
        }
    }
}

private struct ProductSnapshot: Encodable {
    var name: String
    var type: String
    var modules: [String]

    init(_ product: ResolvedProduct) {
        self.name = product.name
        self.type = String(describing: product.type)
        self.modules = product.modules.map(\.name).sorted()
    }
}
