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
import Foundation
import Subprocess
import SwiftSyntax
import SwiftParser
#if canImport(System)
import System
#else
import SystemPackage
#endif

enum SwiftInterfaceError: Error {
    case swiftInterfaceFailed
    case swiftInterfaceNoOutput
}

// Utility to load up the synthesized interface file for the C module into SwiftSyntax
func parseInterface(
    moduleName: String,
    outputDir: FilePath,
    triple: Triple,
    sdk: FilePath?,
    clangResourceDir: FilePath?,
    swiftResourceDir: FilePath?,
    headerPaths: [FilePath]
) async throws -> SourceFileSyntax {
    var synthArgs = [
        "-I", outputDir.string,
        "-module-name", moduleName,
        "-target", triple.description,
    ] + headerPaths.flatMap { ["-I", $0.string] }

    #if os(macOS)
    // Use xcrun to find it for the current toolchain
    let executable: Executable = .name("xcrun")
    synthArgs = ["swift-synthesize-interface"] + synthArgs
    #else
    // Assume the toolchain is in the PATH
    let executable: Executable = .name("swift-synthesize-interface")
    #endif

    if let sdk {
        synthArgs += ["-sdk", sdk.string]
    }

    if let clangResourceDir {
        synthArgs += ["-Xcc", "-resource-dir", "-Xcc", clangResourceDir.string]
    }

    if let swiftResourceDir {
        synthArgs += ["-resource-dir", swiftResourceDir.string]
    }

    for headerPath in headerPaths {
        synthArgs += ["-I", headerPath.string]
    }

    let interface = try await Subprocess.run(
        executable,
        arguments: .init(synthArgs),
        output: .string(limit: .max),
        error: .currentStandardError
    )
    guard interface.terminationStatus.isSuccess else {
        throw SwiftInterfaceError.swiftInterfaceFailed
    }
    guard let source = interface.standardOutput else {
        throw SwiftInterfaceError.swiftInterfaceNoOutput
    }

    return Parser.parse(source: source)
}
