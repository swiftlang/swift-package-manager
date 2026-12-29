//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import ArgumentParser
package import Basics
import Foundation
import PackageGraph
import PackageModel
package import SPMBuildCore

#if USE_IMPL_ONLY_IMPORTS
@_implementationOnly import DriverSupport
#else
import DriverSupport
#endif

import Subprocess
#if canImport(System)
import System
#else
import SystemPackage
#endif

/// A wrapper for swift-symbolgraph-extract tool.
package struct SymbolGraphExtract {
    let fileSystem: FileSystem
    let tool: AbsolutePath
    let observabilityScope: ObservabilityScope
    
    var skipSynthesizedMembers = false
    var minimumAccessLevel = AccessLevel.public
    var skipInheritedDocs = false
    var includeSPISymbols = false
    var emitExtensionBlockSymbols = false
    var outputFormat = OutputFormat.json(pretty: false)

    /// Access control levels.
    public enum AccessLevel: String, RawRepresentable, CaseIterable, ExpressibleByArgument {
        // The cases reflect those found in `include/swift/AST/AttrKind.h` of the swift compiler (at commit ca96a2b)
        case `private`, `fileprivate`, `internal`, `package`, `public`, `open`
    }

    /// Output format of the generated symbol graph.
    public enum OutputFormat {
        /// JSON format, optionally "pretty-printed" be more human-readable.
        case json(pretty: Bool)
    }
    
    /// The result of running `swift-symbolgraph-extract`.
    package struct ExtractionResult {
        /// Whether the tool exited with a success (zero) status.
        package let exitedSuccessfully: Bool
        /// The combined standard output and standard error emitted by the tool.
        package let output: String
        /// The command line used to invoke the tool, including the tool path.
        package let arguments: [String]
    }

    /// Creates a symbol graph for `module` in `outputDirectory` using the build information from `buildPlan`.
    /// `verboseOutput` specifies how much console output to ask the tool to emit.
    package func extractSymbolGraph(
        for description: ModuleBuildDescription,
        outputDirectory: AbsolutePath,
        verboseOutput: Bool
    ) async throws -> ExtractionResult {
        try self.fileSystem.createDirectory(outputDirectory, recursive: true)

        // Construct arguments for extracting symbols for a single target.
        var commandLine = [self.tool.pathString]
        commandLine += try description.symbolGraphExtractArguments()

        // FIXME: everything here should be in symbolGraphExtractArguments
        if verboseOutput {
            commandLine += ["-v"]
        }
        commandLine += ["-minimum-access-level", minimumAccessLevel.rawValue]
        if skipSynthesizedMembers {
            commandLine += ["-skip-synthesized-members"]
        }
        if skipInheritedDocs {
            commandLine += ["-skip-inherited-docs"]
        }
        if includeSPISymbols {
            commandLine += ["-include-spi-symbols"]
        }

        let extensionBlockSymbolsFlag = emitExtensionBlockSymbols ? "-emit-extension-block-symbols" : "-omit-extension-block-symbols"
        if DriverSupport.checkSupportedFrontendFlags(
            flags: [extensionBlockSymbolsFlag.trimmingCharacters(in: ["-"])],
            toolchain: description.buildParameters.toolchain,
            fileSystem: fileSystem
        ) {
            commandLine += [extensionBlockSymbolsFlag]
        } else {
            observabilityScope.emit(warning: "dropped \(extensionBlockSymbolsFlag) flag because it is not supported by this compiler version")
        }

        switch outputFormat {
        case .json(let pretty):
            if pretty {
                commandLine += ["-pretty-print"]
            }
        }
        commandLine += ["-output-dir", outputDirectory.pathString]

        // Run the extraction.
        let result = try await Subprocess.run(
            .path(FilePath(self.tool.pathString)),
            arguments: Subprocess.Arguments(Array(commandLine.dropFirst())),
            output: .bytes(limit: .max),
            error: .combinedWithOutput
        )
        return ExtractionResult(
            exitedSuccessfully: result.terminationStatus.isSuccess,
            output: String(decoding: result.standardOutput, as: UTF8.self),
            arguments: commandLine
        )
    }
}
