//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import ArgumentParser
import Basics
import Commands
import CoreCommands
import Foundation
import PackageModel
import PackageRegistry
import Workspace

public struct PackageRegistryCommand: AsyncParsableCommand {
    public static var configuration = CommandConfiguration(
        commandName: "package-registry",
        _superCommandName: "swift",
        abstract: "Interact with package registry and manage related configuration.",
        discussion: "SEE ALSO: swift package",
        version: SwiftVersion.current.completeDisplayString,
        subcommands: [
            Set.self,
            Unset.self,
            Login.self,
            Logout.self,
            Publish.self,
            Search.self,
        ],
        helpNames: [.short, .long, .customLong("help", withSingleDash: true)]
    )

    @OptionGroup()
    var globalOptions: GlobalOptions

    public init() {}

    struct Set: AsyncSwiftCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set a custom registry."
        )

        @OptionGroup(visibility: .hidden)
        var globalOptions: GlobalOptions

        @Flag(help: "Apply settings to all projects for this user.")
        var global: Bool = false

        @Option(help: "Associate the registry with a given scope.")
        var scope: String?

        @Flag(name: .customLong("allow-insecure-http"), help: "Use a non-HTTPS registry URL.")
        var allowInsecureHTTP: Bool = false

        @Argument(help: "The registry URL.")
        var url: URL

        var registryURL: URL {
            self.url
        }

        func run(_ swiftCommandState: SwiftCommandState) async throws {
            let configuration = try getRegistriesConfig(swiftCommandState, global: self.global)
            let authenticated = try configuration.configuration.authentication(for: self.registryURL) != nil
            if self.allowInsecureHTTP, authenticated {
                throw ValidationError.insecureURLWithAuthentication(self.registryURL)
            }
            try self.registryURL.validateRegistryURL(allowHTTP: self.allowInsecureHTTP)

            let scope = try scope.map(PackageIdentity.Scope.init(validating:))

            let set: (inout RegistryConfiguration) throws -> Void = { configuration in
                let registry = Registry(url: self.registryURL, supportsAvailability: false)
                if let scope {
                    configuration.scopedRegistries[scope] = registry
                } else {
                    configuration.defaultRegistry = registry
                }
            }

            if self.global {
                try configuration.updateShared(with: set)
            } else {
                try configuration.updateLocal(with: set)
            }
        }
    }

    struct Unset: AsyncSwiftCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove a configured registry."
        )

        @OptionGroup(visibility: .hidden)
        var globalOptions: GlobalOptions

        @Flag(help: "Apply settings to all projects for this user.")
        var global: Bool = false

        @Option(help: "Associate the registry with a given scope.")
        var scope: String?

        func run(_ swiftCommandState: SwiftCommandState) async throws {
            let scope = try scope.map(PackageIdentity.Scope.init(validating:))

            let unset: (inout RegistryConfiguration) throws -> Void = { configuration in
                if let scope {
                    guard let _ = configuration.scopedRegistries[scope] else {
                        throw ConfigurationError.missingScope(scope)
                    }
                    configuration.scopedRegistries.removeValue(forKey: scope)
                } else {
                    guard let _ = configuration.defaultRegistry else {
                        throw ConfigurationError.missingScope()
                    }
                    configuration.defaultRegistry = nil
                }
            }

            let configuration = try getRegistriesConfig(swiftCommandState, global: self.global)
            if self.global {
                try configuration.updateShared(with: unset)
            } else {
                try configuration.updateLocal(with: unset)
            }
        }
    }

    // common utility

    enum ConfigurationError: Swift.Error {
        case missingScope(PackageIdentity.Scope? = nil)
    }

    enum ValidationError: Swift.Error {
        case invalidURL(URL)
        case insecureHTTP(URL)
        case invalidPackageIdentity(PackageIdentity)
        case unknownRegistry
        case unknownCredentialStore
        case invalidCredentialStore(Error)
        case credentialLengthLimitExceeded(Int)
        case incompleteClientCertificate
        case multipleClientIdentities
        case ambiguousIdentityCommonName(String, [KeychainIdentityAttributes])
        case identityCommonNameNotFound(String)
        case identityHashNotFound(String)
        case keychainUnavailable
        case insecureURLWithAuthentication(URL)
    }

    static func getRegistriesConfig(_ swiftCommandState: SwiftCommandState, global: Bool) throws -> Workspace.Configuration.Registries {
        if global {
            let sharedRegistriesFile = Workspace.DefaultLocations.registriesConfigurationFile(
                at: swiftCommandState.sharedConfigurationDirectory
            )
            // Workspace not needed when working with user-level registries config
            return try .init(
                fileSystem: swiftCommandState.fileSystem,
                localRegistriesFile: .none,
                sharedRegistriesFile: sharedRegistriesFile
            )
        } else {
            let workspace = try swiftCommandState.getActiveWorkspace()
            return try .init(
                fileSystem: swiftCommandState.fileSystem,
                localRegistriesFile: workspace.location.localRegistriesConfigurationFile,
                sharedRegistriesFile: workspace.location.sharedRegistriesConfigurationFile
            )
        }
    }
}

extension URL {
    func validateRegistryURL(allowHTTP: Bool = false) throws {
        if self.scheme == "https" {
            return
        }
        if self.scheme == "http" {
            guard allowHTTP else {
                throw PackageRegistryCommand.ValidationError.insecureHTTP(self)
            }
            return
        }
        throw PackageRegistryCommand.ValidationError.invalidURL(self)
    }
}

extension PackageRegistryCommand.ConfigurationError: CustomStringConvertible {
    var description: String {
        switch self {
        case .missingScope(let scope?):
            return "No existing entry for scope: \(scope)"
        case .missingScope:
            return "No existing entry for default scope"
        }
    }
}

extension PackageRegistryCommand.ValidationError: CustomStringConvertible {
    var description: String {
        switch self {
        case .invalidURL(let url):
            return "invalid URL: \(url)"
        case .insecureHTTP(let url):
            return "insecure HTTP URL: \(url)"
        case .invalidPackageIdentity(let identity):
            return "invalid package identifier '\(identity)'"
        case .unknownRegistry:
            return "unknown registry, is one configured?"
        case .unknownCredentialStore:
            return "no credential store available"
        case .invalidCredentialStore(let error):
            return "credential store is invalid: \(error.interpolationDescription)"
        case .credentialLengthLimitExceeded(let limit):
            return "password or access token must be \(limit) characters or less"
        case .incompleteClientCertificate:
            return "Both '--cert' and '--key' are required when one of them is set."
        case .multipleClientIdentities:
            return "Only one client identity may be specified: choose one of '--cert'/'--key', '--identity-common-name', or '--identity-hash'."
        case .ambiguousIdentityCommonName(let commonName, let matches):
            let rows = matches.map { "  \($0.hash)  \"\($0.commonName ?? commonName)\"" }
            return (["More than one identity has a Common Name of '\(commonName)':"] + rows + [
                "Use --identity-hash instead.",
            ]).joined(separator: "\n")
        case .identityCommonNameNotFound(let commonName):
            return "No identity with a Common Name of '\(commonName)' was found in the keychain."
        case .identityHashNotFound(let hash):
            return "No identity with hash '\(hash)' was found in the keychain."
        case .keychainUnavailable:
            return "Keychain identities are only available on macOS. Use '--cert' and '--key' instead."
        case .insecureURLWithAuthentication(let url):
            return "'--allow-insecure-http' has no effect on '\(url)' because authentication is configured for it. Remove the authentication entry with 'swift package-registry logout', or use an https URL."
        }
    }
}
