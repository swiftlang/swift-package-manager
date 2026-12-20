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
#if canImport(System)
import System
#else
import SystemPackage
#endif

enum ASTLoadingError: Error {
    case astFailed
    case noNodes
}

class ASTNode: Codable {
    var kind: String?
    var name: String?
    var tagUsed: String?
    var type: ASTType?
    var text: String?
    var inner: [ASTNode]?
    var loc: Loc?

    struct ASTType: Codable {
        var qualType: String
    }

    struct Loc: Codable {
        var file: String?
    }

    func `in`(headerPath: [FilePath]) -> Bool {
        guard let path = loc?.file.map({ FilePath($0) }) else {
            return false
        }
        return headerPath.contains(where: { path.starts(with: $0) })
    }

    var returnType: String? {
        guard kind == "FunctionDecl", let match = type?.qualType.firstMatch(of: #/^([^(]+)\(/#) else {
            return nil
        }
        let type = String(match.1).trimmingCharacters(in: .whitespaces)
        return type == "void" ? nil : type
    }
}
