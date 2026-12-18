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

struct PublishAuthorizationMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard !request.auth.has(AuthenticatedUser.self) else {
            return try await next.respond(to: request)
        }
        guard let grant = request.auth.get(PublishGrant.self) else {
            throw ProblemDetails.unauthorized("authentication required")
        }
        let package = try request.packageIdentifier()
        let version = try request.packageVersion()
        guard grant.package == package, grant.version == version else {
            throw ProblemDetails(status: .forbidden, detail: "publish token does not grant \(package) \(version)")
        }
        return try await next.respond(to: request)
    }
}
