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
import Subprocess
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

    @Option(help: "The sysroot to use when building the clang AST")
    var sysroot: FilePath

    @Option(help: "The triple")
    var triple: Triple

    @Option(help: "Header paths for C library")
    var headerPath: [FilePath] = []

    @Option(help: "Header paths for C library's dependencies")
    var includePath: [FilePath] = []

    @Option(help: "Modules to import in generated interface")
    var `import`: [String] = []

    func run() async throws {
        let none = FilePath("/none")

        let moduleMap = """
        module \(moduleName) [system] {
            header "\(moduleName).h"
            export *
        }
        """
        FileManager.default.createFile(
            atPath: outputDir.appending("module.modulemap").string,
            contents: moduleMap.data(using: .utf8)
        )

        // Generate the bindings
        var clangArgs = [
            "-Xclang", "-ast-dump=json", "-fsyntax-only", "-target", triple.description
        ] + headerPath.flatMap { ["-I", $0.string] }
          + includePath.flatMap { ["-I", $0.string] }

        if sysroot != none {
            clangArgs += ["--sysroot", sysroot.string]
        }

        clangArgs.append(outputDir.appending("\(moduleName).h").string)

        let clangOutput = try await Subprocess.run(
            .name("clang"),
            arguments: .init(clangArgs),
            output: .data(limit: .max),
            error: .currentStandardError)
        guard clangOutput.terminationStatus.isSuccess else {
            print("clang AST gen failed:", clangArgs)
            throw ASTLoadingError.astFailed
        }

        let ast = try JSONDecoder().decode(ASTNode.self, from: clangOutput.standardOutput)

        guard let nodes = ast.inner else {
            throw ASTLoadingError.noNodes
        }

        var lastFile: String? = nil
        for node in nodes {
            if let file = node.loc?.file {
                lastFile = file
            } else if let lastFile {
                if var loc = node.loc {
                    loc.file = lastFile
                    node.loc = loc
                } else {
                    node.loc = .init(file: lastFile)
                }
            }
        }

        let opaqueStructs = nodes.filter {
            $0.kind == "RecordDecl" && $0.tagUsed == "struct"
        }.filter {
            if let nodes = $0.inner, nodes.contains(where: { $0.kind == "FieldDecl"}) {
                return false
            }

            return true
        }

        let opaqueStructSet = Set(opaqueStructs.compactMap(\.name).map({ Substring($0) }))

        let regexStructPointer = #/struct +([^ \*]+)/#
        let regexTypedefPointer = #/([^ \*]+) *\*/#
        let regexConstTypedefPointer = #/const *([^ \*]+) *\*/#
        let regexTypedefPointerPointer = #/([^ \*]+) *\* *\*/#
        let regexTypedefPointerConstPointer = #/([^ \*]+) *\* *const *\*/#

        let primitiveMap = [
            "bool": "CBool",
            "int": "CInt",
            "char": "CChar",
            "float": "CFloat",
            "double": "CDouble",
            "va_list": "CVaListPointer",
            "wchar_t": "wchar_t",
        ]

        func typeString(_ type: String) -> String {
            if let match = type.wholeMatch(of: regexTypedefPointer) {
                if match.1 == "void" {
                    return "UnsafeMutableRawPointer!"
                } else if typedefSet.contains(match.1) {
                    return String(match.1)
                } else if let primitive = primitiveMap[String(match.1)] {
                    return "inout \(primitive)"
                } else {
                    return "UnsafeMutablePointer<\(String(match.1))>"
                }
            } else if let match = type.wholeMatch(of: regexConstTypedefPointer) {
                if typedefSet.contains(match.1) {
                    return String(match.1)
                } else if match.1 == "void" {
                    return "UnsafeRawPointer!"
                } else if let primitive = primitiveMap[String(match.1)] {
                    return "UnsafePointer<\(primitive)>!"
                } else {
                    return "UnsafePointer<\(match.1)>!"
                }
            } else if let match = type.wholeMatch(of: regexTypedefPointerPointer) {
                if typedefSet.contains(match.1) {
                    return "inout \(match.1)"
                } else {
                    return "inout UnsafeMutablePointer<\(match.1)>!"
                }
            } else if let match = type.wholeMatch(of: regexTypedefPointerConstPointer) {
                if typedefSet.contains(match.1) {
                    return "inout \(match.1)"
                } else {
                    return "UnsafeMutablePointer<\(match.1)>!"
                }
            } else if let primitive = primitiveMap[type] {
                return primitive
            } else if type.wholeMatch(of: #/unsigned +short/#) != nil {
                return "CUnsignedShort"
            } else if type.wholeMatch(of: #/const +char *\*/#) != nil {
                return "UnsafePointer<CChar>!"
            } else if type.wholeMatch(of: #/const +char *\* *const *\*/#) != nil {
                return "UnsafePointer<UnsafePointer<CChar>?>!"
            } else if type.wholeMatch(of: #/const +void *\* *const *\*/#) != nil {
                return "UnsafePointer<UnsafeRawPointer?>!"
            } else if type.wholeMatch(of: #/unsigned +char *\*/#) != nil {
                return "UnsafeMutablePointer<UInt8>!"
            } else if type.wholeMatch(of: #/const +unsigned +char *\*/#) != nil {
                return "UnsafePointer<UInt8>!"
            } else {
                return type
            }
        }

        let typedefs = nodes.filter {
            $0.kind == "TypedefDecl"
        }.filter {
            guard let match = $0.type?.qualType.wholeMatch(of: regexStructPointer) else {
                return false
            }
            return opaqueStructSet.contains(match.1)
        }

        let typedefSet: Set<Substring> = Set(typedefs.compactMap(\.name).map({ Substring($0) }))

        let functions = nodes.filter {
            $0.kind == "FunctionDecl"
        }.filter {
            if let returnType = $0.returnType, let match = returnType.wholeMatch(of: regexTypedefPointer),
                typedefSet.contains(match.1) {
                return true
            }

            guard let nodes = $0.inner else {
                return false
            }

            return nodes.filter({ $0.kind == "ParmVarDecl" }).compactMap({ $0.type?.qualType }).contains(where: {
                guard let match = $0.wholeMatch(of: regexTypedefPointer) else {
                    return false
                }
                return typedefSet.contains(match.1) || opaqueStructSet.contains(match.1)
            })
        }

        let swiftfd = try FileDescriptor.open(
            outputDir.appending("\(moduleName).swift"),
            .writeOnly,
            options: [.create, .truncate],
            permissions: [.ownerReadWrite, .groupRead, .otherRead]
        )

        try swiftfd.closeAfter {
            for im in `import` {
                try swiftfd.writeAll("import \(im)\n".utf8)
            }

            if !`import`.isEmpty {
                try swiftfd.writeAll("\n".utf8)
            }

            try typedefs.filter {
                $0.in(headerPath: headerPath)
            }.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }).forEach {
                guard let name = $0.name else {
                    return
                }

                try swiftfd.writeAll("""
                public struct \(name) {
                    public var pointer: OpaquePointer?
                    public init(_ pointer: OpaquePointer?) {
                        self.pointer = pointer
                    }
                }\n\n
                """.utf8)
            }

            try functions.filter {
                $0.in(headerPath: headerPath)
            }.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }).forEach {
                guard let name = $0.name, let nodes = $0.inner else {
                    return
                }

                // TODO a skip function plugin setting
                let skipFunction: Set<String> = [
                    "SDL_GetAudioStreamInputChannelMap",
                    "SDL_GetAudioStreamOutputChannelMap",
                    "SDL_GetEnvironmentVariables",
                    "SDL_GetGamepadBindings",
                    "SDL_GetGamepadMapping",
                    "SDL_GlobStorageDirectory",
                    "SDL_GetTrayEntries",
                    "SDL_IOprintf",
                    "SDL_RenderDebugTextFormat",
                ]

                if skipFunction.contains(name) {
                    return
                }

                let parameters = nodes.filter { $0.kind == "ParmVarDecl" }
                var paramString = ""
                var args = ""
                for param in parameters {
                    guard let name = param.name, let type = param.type?.qualType else {
                        continue
                    }

                    if !paramString.isEmpty {
                        paramString += ", "
                    }
                    if !args.isEmpty {
                        args += ", "
                    }

                    var arg: String = name
                    if let match = type.wholeMatch(of: regexTypedefPointer) {
                        if typedefSet.contains(match.1) {
                            arg = "\(name).pointer"
                        } else if primitiveMap.keys.contains(String(match.1)) {
                            arg = "&\(name)"
                        }
                    } else if let match = type.wholeMatch(of: regexTypedefPointerPointer) {
                        if typedefSet.contains(match.1) {
                            arg = "&\(name).pointer"
                        } else {
                            arg = "&\(name)"
                        }
                    } else if let match = type.wholeMatch(of: regexTypedefPointerConstPointer) {
                        if typedefSet.contains(match.1) {
                            arg = "&\(name).pointer"
                        } else {
                            arg = "&\(name)"
                        }
                    }

                    paramString += "_ \(name): \(typeString(type))"
                    args += arg
                }

                let returnType: String
                let call: String
                if let type = $0.returnType {
                    returnType = " -> \(typeString(type))"
                    if let match = type.wholeMatch(of: regexTypedefPointer), typedefSet.contains(match.1) {
                        call = "\(match.1)(_\(name)(\(args)))"
                    } else {
                        call = "_\(name)(\(args))"
                    }
                } else {
                    returnType = ""
                    call = "_\(name)(\(args))"
                }

                try swiftfd.writeAll("""
                public func \(name)(\(paramString))\(returnType) {
                    \(call)
                }\n\n
                """.utf8)
            }
        }

        let apifd = try FileDescriptor.open(
            outputDir.appending("\(moduleName).apinotes"),
            .writeOnly,
            options: [.create, .truncate],
            permissions: [.ownerReadWrite, .groupRead, .otherRead]
        )

        try apifd.closeAfter {
            try apifd.writeAll("""
            Name: \(moduleName)
            Functions:\n
            """.utf8)

            try functions.filter {
                $0.in(headerPath: headerPath)
            }.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }).forEach {
                guard let name = $0.name, let nodes = $0.inner else {
                    return
                }
                var params = ""
                nodes.filter { $0.kind == "ParmVarDecl" }.forEach { _ in
                    params += "_:"
                }
                try apifd.writeAll("""
                - Name: \(name)
                  SwiftName: _\(name)(\(params))\n
                """.utf8)
            }
        }
    }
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
