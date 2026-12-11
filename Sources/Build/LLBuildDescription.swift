//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2018-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics
import Foundation
public import LLBuildManifest
public import SPMBuildCore
import PackageGraph
package import PackageModel

package import enum PackageModel.TraitConfiguration

public import struct TSCBasic.ByteString

/// Contains the description of the build that is needed during the execution.
public struct BuildDescription: Codable {
    public typealias CommandName = String
    public typealias TargetName = String
    public typealias CommandLineFlag = String

    /// The Swift compiler invocation targets.
    let swiftCommands: [LLBuildManifest.CmdName: SwiftCompilerTool]

    /// The Swift compiler frontend invocation targets.
    let swiftFrontendCommands: [LLBuildManifest.CmdName: SwiftFrontendTool]

    /// The map of test discovery commands.
    let testDiscoveryCommands: [LLBuildManifest.CmdName: TestDiscoveryTool]

    /// The map of test entry point commands.
    let testEntryPointCommands: [LLBuildManifest.CmdName: TestEntryPointTool]

    /// The map of copy commands.
    let copyCommands: [LLBuildManifest.CmdName: CopyTool]

    /// The map of write commands.
    let writeCommands: [LLBuildManifest.CmdName: WriteAuxiliaryFile]

    /// A flag that indicates this build should perform a check for whether targets only import
    /// their explicitly-declared dependencies
    let explicitTargetDependencyImportCheckingMode: BuildParameters.TargetDependencyImportCheckingMode

    /// Every target's set of dependencies.
    let targetDependencyMap: [TargetName: [TargetName]]

    /// A full swift driver command-line invocation used to dependency-scan a given Swift target
    let swiftTargetScanArgs: [TargetName: [CommandLineFlag]]

    /// A set of all targets with generated source
    let generatedSourceTargetSet: Set<TargetName>

    /// The built test products.
    public let builtTestProducts: [BuiltTestProduct]

    /// The products in the build plan.
    ///
    /// Builds that reuse this description instead of planning again use it to report what they built. `nil` in
    /// descriptions written by older versions of SwiftPM, which are then planned again.
    let builtProducts: [BuiltProduct]?

    /// Whether the plan was made with the sandbox disabled. The plan bakes this into compiler arguments and
    /// plugin commands, so a cached plan made with the other setting can't be reused. `nil` when unknown.
    let sandboxDisabled: Bool?

    /// Distilled information about any plugins defined in the package.
    let pluginDescriptions: [PluginBuildDescription]

    /// The enabled traits of the root package.
    let traitConfiguration: TraitConfiguration?

    public init(
        plan: BuildPlan,
        swiftCommands: [LLBuildManifest.CmdName: SwiftCompilerTool],
        swiftFrontendCommands: [LLBuildManifest.CmdName: SwiftFrontendTool],
        testDiscoveryCommands: [LLBuildManifest.CmdName: TestDiscoveryTool],
        testEntryPointCommands: [LLBuildManifest.CmdName: TestEntryPointTool],
        copyCommands: [LLBuildManifest.CmdName: CopyTool],
        writeCommands: [LLBuildManifest.CmdName: WriteAuxiliaryFile],
        pluginDescriptions: [PluginBuildDescription]
    ) throws {
        try self.init(
            plan: plan,
            swiftCommands: swiftCommands,
            swiftFrontendCommands: swiftFrontendCommands,
            testDiscoveryCommands: testDiscoveryCommands,
            testEntryPointCommands: testEntryPointCommands,
            copyCommands: copyCommands,
            writeCommands: writeCommands,
            pluginDescriptions: pluginDescriptions,
            traitConfiguration: nil,
            sandboxDisabled: nil
        )
    }

    package init(
        plan: BuildPlan,
        swiftCommands: [LLBuildManifest.CmdName: SwiftCompilerTool],
        swiftFrontendCommands: [LLBuildManifest.CmdName: SwiftFrontendTool],
        testDiscoveryCommands: [LLBuildManifest.CmdName: TestDiscoveryTool],
        testEntryPointCommands: [LLBuildManifest.CmdName: TestEntryPointTool],
        copyCommands: [LLBuildManifest.CmdName: CopyTool],
        writeCommands: [LLBuildManifest.CmdName: WriteAuxiliaryFile],
        pluginDescriptions: [PluginBuildDescription],
        traitConfiguration: TraitConfiguration?,
        sandboxDisabled: Bool?
    ) throws {
        self.swiftCommands = swiftCommands
        self.swiftFrontendCommands = swiftFrontendCommands
        self.testDiscoveryCommands = testDiscoveryCommands
        self.testEntryPointCommands = testEntryPointCommands
        self.copyCommands = copyCommands
        self.writeCommands = writeCommands
        self.explicitTargetDependencyImportCheckingMode = plan.destinationBuildParameters.driverParameters
            .explicitTargetDependencyImportCheckingMode
        self.traitConfiguration = traitConfiguration
        self.targetDependencyMap = try plan.targets
            .reduce(into: [TargetName: [TargetName]]()) { partial, targetBuildDescription in
                let deps = try targetBuildDescription.module.recursiveDependencies(
                    satisfying: targetBuildDescription.buildParameters.buildEnvironment
                )
                .compactMap(\.module).map(\.c99name)
                partial[targetBuildDescription.module.c99name] = deps
            }
        var targetCommandLines: [TargetName: [CommandLineFlag]] = [:]
        var generatedSourceTargets: [TargetName] = []
        for description in plan.targets {
            guard case .swift(let desc) = description else {
                continue
            }
            let buildParameters = description.buildParameters
            targetCommandLines[desc.target.c99name] =
                try desc.emitCommandLine(scanInvocation: true) + [
                    "-driver-use-frontend-path", buildParameters.toolchain.swiftCompilerPath.pathString,
                ]
            if case .discovery = desc.testTargetRole {
                generatedSourceTargets.append(desc.target.c99name)
            }
        }
        generatedSourceTargets.append(
            contentsOf: plan.pluginDescriptions
                .map(\.moduleC99Name)
        )
        self.swiftTargetScanArgs = targetCommandLines
        self.generatedSourceTargetSet = Set(generatedSourceTargets)
        self.builtTestProducts = try plan.buildProducts.filter { $0.product.type == .test }.map { desc in
            try BuiltTestProduct(
                productName: desc.product.name,
                umbrellaProductName: nil,
                binaryPath: desc.binaryPath,
                packagePath: desc.package.path,
                testEntryPointPath: desc.product.underlying.testEntryPointPath
            )
        }
        self.builtProducts = try plan.buildProducts.map { desc in
            let kind: BuiltProduct.Kind? = switch desc.product.type {
            case .library(.dynamic): .dynamicLibrary
            case .library(.static), .library(.automatic): .staticLibrary
            case .executable: .executable
            default: nil
            }
            return try BuiltProduct(
                name: desc.product.name,
                kind: kind,
                binaryPath: kind == nil ? nil : desc.binaryPath
            )
        }
        self.sandboxDisabled = sandboxDisabled
        self.pluginDescriptions = pluginDescriptions
    }

    /// The executables and libraries in the build plan, as reported to plugins that request a build.
    var builtArtifacts: [BuildResult.BuiltArtifact] {
        (self.builtProducts ?? []).compactMap { product in
            guard let kind = product.kind, let binaryPath = product.binaryPath else {
                return nil
            }
            let artifactKind: PluginInvocationBuildResult.BuiltArtifact.Kind = switch kind {
            case .executable: .executable
            case .dynamicLibrary: .dynamicLibrary
            case .staticLibrary: .staticLibrary
            }
            return BuildResult.BuiltArtifact(
                name: product.name,
                artifact: .init(path: binaryPath.pathString, kind: artifactKind),
                umbrellaTestProductName: nil
            )
        }
    }

    /// A product in the build plan.
    struct BuiltProduct: Codable {
        enum Kind: String, Codable {
            case executable, dynamicLibrary, staticLibrary
        }

        /// The product name.
        let name: String

        /// The kind of binary the product builds, or `nil` for products that aren't reported as built artifacts
        /// (tests, macros, plugins and snippets).
        let kind: Kind?

        /// The path of the binary, for products with a `kind`.
        let binaryPath: AbsolutePath?
    }

    public func write(fileSystem: Basics.FileSystem, path: AbsolutePath) throws {
        let encoder = JSONEncoder.makeWithDefaults()
        let data = try encoder.encode(self)
        try fileSystem.writeFileContents(path, bytes: ByteString(data))
    }

    public static func load(fileSystem: Basics.FileSystem, path: AbsolutePath) throws -> BuildDescription {
        let contents: Data = try fileSystem.readFileContents(path)
        let decoder = JSONDecoder.makeWithDefaults()
        return try decoder.decode(BuildDescription.self, from: contents)
    }
}
