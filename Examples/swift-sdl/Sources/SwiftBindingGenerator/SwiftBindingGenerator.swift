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
import ArgumentParser
import SwiftSyntax
import SwiftParser
#if canImport(System)
import System
#else
import SystemPackage
#endif

@main
struct SwiftBindingGenerator: AsyncParsableCommand {
    @Option(help: "The module name.")
    var moduleName: String

    @Option(help: "The directory where to output files")
    var outputDir: FilePath

    @Option(help: "The SDK to use when running the Swift interface generator")
    var sdk: FilePath

    @Option(help: "The sysroot to use when building the clang AST")
    var sysroot: FilePath

    @Option(help: "The triple")
    var triple: Triple

    @Option(help: "swift resource dir")
    var swiftResourceDir: FilePath

    @Option(help: "clang resource dir")
    var clangResourceDir: FilePath

    @Option(help: "Header paths from dependencies")
    var headerPath: [FilePath] = []

    @Option(help: "Wrapper types listing files from dependencies")
    var typesFile: [FilePath] = []

    func run() async throws {
        let modulemapFile = outputDir.appending("module.modulemap")
        let headerFile = outputDir.appending("\(moduleName).h")
        let apinotesFile = outputDir.appending("\(moduleName).apinotes")
        let bindingsFile = outputDir.appending("\(moduleName).swift")
        let myTypesFile = outputDir.appending("types.json")

        let moduleMap = """
        module \(moduleName) [system] {
            header "\(moduleName).h"
            export *
        }
        """
        FileManager.default.createFile(atPath: modulemapFile.string, contents: moduleMap.data(using: .utf8))

        // Remove api notes file before we parse the swift interface
        if FileManager.default.fileExists(atPath: apinotesFile.string) {
            try FileManager.default.removeItem(atPath: apinotesFile.string)
        }

        // Load types files
        let decoder = JSONDecoder()
        let depTypes: [String: String] = try typesFile.reduce(into: [:]) {
            let typesData = try Data(contentsOf: URL(filePath: $1.string))
            let types = try decoder.decode(WrappedTypes.self, from: typesData)
            for type in types.types {
                $0[type] = types.moduleName
            }
        }

        let result = try await generateBindings(
            moduleName: moduleName,
            headerFile: headerFile,
            depTypes: depTypes,
            outputDir: outputDir,
            triple: triple,
            sdk: sdk.string != "/none" ? sdk : nil,
            sysroot: sysroot.string != "/none" ? sdk : nil,
            clangResourceDir: clangResourceDir.string != "/none" ? clangResourceDir : nil,
            swiftResourceDir: swiftResourceDir.string != "/none" ? swiftResourceDir : nil,
            headerPaths: headerPath
        )
        FileManager.default.createFile(atPath: bindingsFile.string, contents: result.bindings.description.data(using: .utf8))

        let apiNotes = """
        Name: \(moduleName)
        Functions:\n
        """ + result.functions.map { function in
            let name = function.name.text
            return """
            - Name: \(name)
              SwiftName: _\(name)(\(String(repeating: "_:", count: function.signature.parameterClause.parameters.count)))
            """
        }.joined(separator: "\n")
        FileManager.default.createFile(atPath: apinotesFile.string, contents: apiNotes.data(using: .utf8))

        let wrappedTypes = WrappedTypes(moduleName: moduleName, types: result.wrappedTypes)
        let typesData = try JSONEncoder().encode(wrappedTypes)
        FileManager.default.createFile(atPath: myTypesFile.string, contents: typesData)
    }
}

struct WrappedTypes: Codable {
    let moduleName: String
    let types: [String]
}

extension FilePath: @retroactive ExpressibleByArgument {
    public init?(argument: String) {
        self.init(argument)
    }
}

extension Triple: ExpressibleByArgument {
    public init?(argument: String) {
        self.init(string: argument)
    }
}
