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

import ArgumentParser
import Foundation
import NIOSSL
import OIDCProvider
import Vapor

@main
struct OIDCProviderServer: ArgumentParser.AsyncParsableCommand {
    static let configuration = ArgumentParser.CommandConfiguration(
        commandName: "OIDCProviderServer",
        abstract: "A test OIDC identity provider for trusted publishing against the example registry."
    )

    @ArgumentParser.Option(help: "The port to listen on. The issuer is https://localhost:<port>.")
    var port = 8001

    @ArgumentParser.Option(help: "PEM certificate for TLS.")
    var tlsCert = "../package-registry/certs/cert.pem"

    @ArgumentParser.Option(help: "PEM private key for TLS.")
    var tlsKey = "../package-registry/certs/key.pem"

    func run() async throws {
        guard FileManager.default.fileExists(atPath: tlsCert), FileManager.default.fileExists(atPath: tlsKey) else {
            throw ValidationError("TLS files not found. Run ../package-registry/scripts/generate-cert.sh first.")
        }
        var env = try Environment.detect(arguments: [CommandLine.arguments[0]])
        try LoggingSystem.bootstrap(from: &env)
        let app = try await Application.make(env)
        do {
            let issuer = "https://localhost:\(port)"
            try configureTLS(app)
            try await configure(app, provider: IdentityProvider(issuer: issuer))
            app.logger.notice("Issuer: \(issuer)")
            try await app.execute()
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    private func configureTLS(_ app: Application) throws {
        let certificates = try NIOSSLCertificate.fromPEMFile(tlsCert).map { NIOSSLCertificateSource.certificate($0) }
        var tls = TLSConfiguration.makeServerConfiguration(
            certificateChain: certificates,
            privateKey: .privateKey(try NIOSSLPrivateKey(file: tlsKey, format: .pem))
        )
        tls.minimumTLSVersion = .tlsv12
        app.http.server.configuration.tlsConfiguration = tls
        app.http.server.configuration.hostname = "localhost"
        app.http.server.configuration.port = port
    }
}
