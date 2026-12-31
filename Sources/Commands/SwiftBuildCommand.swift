//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import ArgumentParser
import Basics

import Build

@_spi(SwiftPMInternal)
public import CoreCommands

import PackageGraph
import PackageModel

import SPMBuildCore
import XCBuildSupport
import SwiftBuildSupport

import var TSCBasic.stdoutStream

import enum TSCUtility.Diagnostics
import func TSCUtility.getClangVersion
import struct TSCUtility.Version

import Foundation
import SBOMModel
import Workspace

extension BuildSubset {
    var argumentName: String {
        switch self {
        case .allExcludingTests:
            fatalError("no corresponding argument")
        case .allIncludingTests:
            return "--build-tests"
        case .product:
            return "--product"
        case .target:
            return "--target"
        }
    }
}

struct BuildCommandOptions: ParsableArguments {
    /// Returns the build subset specified with the options.
    func buildSubset(observabilityScope: ObservabilityScope) -> BuildSubset? {
        var allSubsets: [BuildSubset] = []

        if let product {
            allSubsets.append(.product(product))
        }

        if let target {
            allSubsets.append(.target(target))
        }

        if buildTests {
            allSubsets.append(.allIncludingTests)
        }

        guard allSubsets.count < 2 else {
            observabilityScope.emit(.mutuallyExclusiveArgumentsError(arguments: allSubsets.map{ $0.argumentName }))
            return nil
        }

        return allSubsets.first ?? .allExcludingTests
    }

    /// If the test should be built.
    @Flag(help: "Build both source and test targets.")
    var buildTests: Bool = false

    /// Whether to enable code coverage.
    @Flag(
        name: [
            .customLong("coverage"),
        ],
        inversion: .prefixedEnableDisable,
        help: "Enable code coverage.",
    )
    var _enableCoverage: Bool = false

    /// Whether to enable code coverage. (deprecated options)
    @Flag(
        name: [
            .customLong("code-coverage"),
        ],
        inversion: .prefixedEnableDisable,
        help: "Enable code coverage. (deprecated. use '--enable-coverage/--disable-coverage' instead)",
    )
    var _enableCodeCoverageDeprecated: Bool?

    var enableCodeCoverage: Bool {
        return self._enableCoverage || (self._enableCodeCoverageDeprecated ?? false)
    }

    /// Determines whether the build command prints the binary output path.
    @Flag(name: .customLong("show-bin-path"), help: "Print the binary output path.")
    var shouldPrintBinPath: Bool = false

    /// Determines whether the build command prints the path of the output of the specified product or target.
    @Flag(
        name: .customLong("show-output-path"),
        help: """
        Print the path of the output of the product or target specified using `--product` or `--target`, without \
        building it: the binary of a product or macro, or the `.swiftmodule` of a Swift library target.
        """
    )
    var shouldPrintOutputPath: Bool = false

    /// Whether to output a graphviz file visualization of the combined job graph for all targets
    @Flag(name: .customLong("print-manifest-job-graph"),
          help: "Write the command graph for the build manifest as a Graphviz file.")
    var printManifestGraphviz: Bool = false

    /// Whether to output a graphviz file visualization of the PIF JSON sent to Swift Build.
    @Flag(name: .customLong("print-pif-manifest-graph"),
          help: "Write the PIF JSON sent to Swift Build as a Graphviz file.")
    var printPIFManifestGraphviz: Bool = false

    /// Specific target to build.
    @Option(help: "Build the specified target.")
    var target: String?

    /// Specific product to build.
    @Option(help: "Build the specified product.")
    var product: String?

    /// Testing library options.
    ///
    /// These options are no longer used but are needed by older versions of the
    /// Swift VSCode plugin. They will be removed in a future update.
    @OptionGroup(visibility: .private)
    var testLibraryOptions: TestLibraryOptions

    /// Determines whether the binary should statically link the Swift stdlib.
    @Flag(name: .customLong("static-swift-stdlib"), inversion: .prefixedNo, help: "Determines whether Swift stdlib links statically.")
    public var shouldLinkStaticSwiftStdlib: Bool = false

    @OptionGroup(title: "Software Bill of Materials (SBOM)")
    var sbom: SBOMOptions
}

/// swift-build command namespace
public struct SwiftBuildCommand: AsyncSwiftCommand {
    public static var configuration = CommandConfiguration(
        commandName: "build",
        _superCommandName: "swift",
        abstract: "Build sources into binary products.",
        discussion: "SEE ALSO: swift run, swift package, swift test",
        version: SwiftVersion.current.completeDisplayString,
        helpNames: [.short, .long, .customLong("help", withSingleDash: true)])

    @OptionGroup()
    public var globalOptions: GlobalOptions

    @OptionGroup()
    var options: BuildCommandOptions

    public func run(_ swiftCommandState: SwiftCommandState) async throws {

        if options._enableCodeCoverageDeprecated != nil {
            swiftCommandState.observabilityScope.emit(Basics.Diagnostic.deprecatedEnableDisableCoverage)
        }

        if options.shouldPrintBinPath {
            let buildSystem = try await swiftCommandState.createBuildSystem()
            return try await print(buildSystem.buildProductsPath(for: swiftCommandState.productsBuildParameters).description)
        }

        if options.shouldPrintOutputPath {
            return try await print(self.outputPath(swiftCommandState).pathString)
        }

        if options.printManifestGraphviz {
            // FIXME: Doesn't seem ideal that we need an explicit build operation, but this concretely uses the `LLBuildManifest`.
            guard let buildOperation = try await swiftCommandState.createBuildSystem(
                explicitBuildSystem: .native,
            ) as? BuildOperation else {
                throw StringError("asked for native build system but did not get it")
            }
            let buildManifest = try await buildOperation.getBuildManifest()
            var serializer = DOTManifestSerializer(manifest: buildManifest)
            // Print to stdout.
            let outputStream = stdoutStream
            serializer.writeDOT(to: outputStream)
            outputStream.flush()
            return
        }

        guard let subset = options.buildSubset(observabilityScope: swiftCommandState.observabilityScope) else {
            throw ExitCode.failure
        }

        var productsBuildParameters = try swiftCommandState.productsBuildParameters
        var toolsBuildParameters = try swiftCommandState.toolsBuildParameters

        if self.options.enableCodeCoverage {
            productsBuildParameters.testingParameters.enableCodeCoverage = true
            toolsBuildParameters.testingParameters.enableCodeCoverage = true
        }

        if self.options.printPIFManifestGraphviz {
            productsBuildParameters.printPIFManifestGraphviz = true
            toolsBuildParameters.printPIFManifestGraphviz = true
        }

        if swiftCommandState.options.build.enableCodesizeProfile {
            var driverParameters = productsBuildParameters.driverParameters
            driverParameters.codesizeProfileEnabled = true
            driverParameters.emitSILFiles = true
            driverParameters.emitIRFiles = true
            driverParameters.emitOptimizationRecord = true

            if let outputDir = swiftCommandState.options.build.codesizeProfileOutputDirectory {
                let outputPath = try AbsolutePath(validating: outputDir, relativeTo: swiftCommandState.originalWorkingDirectory)
                driverParameters.silOutputDirectory = outputPath
                driverParameters.irOutputDirectory = outputPath
                driverParameters.optimizationRecordDirectory = outputPath
            }
            productsBuildParameters.driverParameters = driverParameters
        }

        do {
            try await build(
                swiftCommandState,
                subset: subset,
                productsBuildParameters: productsBuildParameters,
                toolsBuildParameters: toolsBuildParameters,
            )
        } catch SwiftBuildSupport.PIFGenerationError.printedPIFManifestGraphviz {
            throw ExitCode.success
        } catch _ as Diagnostics {
            throw ExitCode.failure
        }
    }

    /// The path of the output of the product or target that the command line specifies.
    private func outputPath(_ swiftCommandState: SwiftCommandState) async throws -> AbsolutePath {
        guard let subset = options.buildSubset(observabilityScope: swiftCommandState.observabilityScope) else {
            throw ExitCode.failure
        }

        let buildSystem = try await swiftCommandState.createBuildSystem()
        let productsBuildParameters = try swiftCommandState.productsBuildParameters
        let toolsBuildParameters = try swiftCommandState.toolsBuildParameters
        let graph = try await buildSystem.getPackageGraph()

        func macroPath(for product: ResolvedProduct) async throws -> AbsolutePath {
            try await buildSystem.buildProductsPath(for: toolsBuildParameters)
                .appending(toolsBuildParameters.macroRelativePath(for: product))
        }

        switch subset {
        case .product(let name, _):
            guard let product = graph.product(for: name) else {
                throw StringError("no product named '\(name)'")
            }
            switch product.type {
            case .library(.automatic), .plugin:
                throw StringError("product '\(name)' has no binary of its own; specify one of its targets using '--target' instead")
            case .macro:
                return try await macroPath(for: product)
            case .test where productsBuildParameters.buildSystemKind == .native && product.hasDirectMacroDependencies:
                return try await buildSystem.binaryPath(for: product, parameters: toolsBuildParameters)
            case .test where productsBuildParameters.buildSystemKind == .swiftbuild && product.modules.contains(where: \.isTestSupportModule):
                throw StringError("'\(name)' is a test support library and has no test binary")
            case .executable, .snippet, .library, .test:
                return try await buildSystem.binaryPath(for: product, parameters: productsBuildParameters)
            }

        case .target(let name, _):
            guard let module = graph.module(for: name) else {
                throw StringError("no target named '\(name)'")
            }
            switch module.type {
            case .macro:
                // Every macro target has a product of the same name.
                guard let product = graph.allProducts.first(where: { $0.type == .macro && $0.name == name }) else {
                    throw InternalError("no product for macro '\(name)'")
                }
                return try await macroPath(for: product)
            case .library where module.underlying is SwiftModule:
                return try await buildSystem.buildProductsPath(for: productsBuildParameters)
                    .appending(productsBuildParameters.swiftModuleRelativePath(for: module))
            default:
                throw StringError("'--show-output-path' supports only Swift library and macro targets, and '\(name)' is neither")
            }

        case .allExcludingTests, .allIncludingTests:
            throw StringError("'--show-output-path' requires '--product' or '--target'")
        }
    }

    private func build(
        _ swiftCommandState: SwiftCommandState,
        subset: BuildSubset,
        productsBuildParameters: BuildParameters,
        toolsBuildParameters: BuildParameters,
    ) async throws {
        let buildSystem = try await swiftCommandState.createBuildSystem(
            explicitProduct: options.product,
            shouldLinkStaticSwiftStdlib: options.shouldLinkStaticSwiftStdlib,
            productsBuildParameters: productsBuildParameters,
            toolsBuildParameters: toolsBuildParameters,
            // command result output goes on stdout
            // ie "swift build" should output to stdout
            outputStream: TSCBasic.stdoutStream
        )
        let buildResult = try await buildSystem.build(subset: subset, buildOutputs: try await getBuildOutputs())
        try await processBuildResult(swiftCommandState, buildSystem: buildSystem, buildResult: buildResult)
    }

    private func getBuildOutputs() async throws -> [BuildOutput] {
        return try self.options.sbom.sbomSpecs.isEmpty ? [] : [.dependencyGraph]
    }

    private func processBuildResult(
        _ swiftCommandState: SwiftCommandState,
        buildSystem: any BuildSystem,
        buildResult: BuildResult) async throws {
        if try !self.options.sbom.sbomSpecs.isEmpty {
            try await generateSBOMs(swiftCommandState, buildSystem, buildResult)
        }
    }

    private func generateSBOMs(
        _ swiftCommandState: SwiftCommandState,
        _ buildSystem: any BuildSystem,
        _ buildResult: BuildResult) async throws {
        do {
            guard try self.options.sbom.sbomSpecs.isEmpty || options.target == nil else {
                throw SBOMModel.SBOMCommandError.targetFlagNotSupported
            }
            let workspace = try swiftCommandState.getActiveWorkspace()
            let packageGraph = try await buildSystem.getPackageGraph()
            let resolvedPackagesStore = try workspace.resolvedPackagesStore.load()
            let input = SBOMInput(
                modulesGraph: packageGraph,
                dependencyGraph: buildResult.dependencyGraph,
                store: resolvedPackagesStore,
                filter: try self.options.sbom.sbomFilter,
                product: options.product,
                specs: try self.options.sbom.sbomSpecs,
                dir: await SBOMCreator.resolveSBOMDirectory(from: self.options.sbom.sbomDirectory, withDefault: try await buildSystem.buildProductsPath(for: swiftCommandState.productsBuildParameters)),
                observabilityScope: swiftCommandState.observabilityScope
            )

            let creator = SBOMCreator(input: input)
            try await creator.createSBOMsWithLogging()
            if self.globalOptions.build.buildSystem != .swiftbuild {
                swiftCommandState.observabilityScope.emit(warning: "generating SBOM(s) without `--build-system swiftbuild` flag creates SBOM(s) without build-time conditionals.")
            }
        } catch {
            if self.options.sbom.sbomWarningOnly {
                swiftCommandState.observabilityScope.emit(warning: "SBOM generation failed: \(error.localizedDescription)")
            } else {
                throw error
            }
        }
    }

    public init() {}
}
