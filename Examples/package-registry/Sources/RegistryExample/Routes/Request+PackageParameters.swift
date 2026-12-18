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

import Vapor

extension Request {
    func packageIdentifier() throws -> PackageIdentifier {
        do {
            return try PackageIdentifier(scope: parameters.require("scope"), name: parameters.require("name"))
        } catch PackageIdentifierError.invalidScope {
            throw ProblemDetails.badRequest("invalid package scope")
        } catch PackageIdentifierError.invalidName {
            throw ProblemDetails.badRequest("invalid package name")
        }
    }

    func packageVersion() throws -> PackageVersion {
        do {
            return try PackageVersion(parameters.require("version"))
        } catch {
            throw ProblemDetails.badRequest("invalid version")
        }
    }
}
