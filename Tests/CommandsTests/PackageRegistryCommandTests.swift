//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import Commands
import Foundation
import PackageLoading
import PackageModel
import PackageRegistry
@testable import PackageRegistryCommand
import struct SPMBuildCore.BuildSystemProvider
import PackageSigning
import SourceControl
import _InternalTestSupport
import TSCclibc // for SPM_posix_spawn_file_actions_addchdir_np_supported
import Workspace
import Testing

#if canImport(Android)
import Android
#endif

import enum TSCBasic.JSON
import struct Basics.AsyncProcessResult
import struct TSCUtility.Version

let defaultRegistryBaseURL = URL("https://packages.example.com")
let customRegistryBaseURL = URL("https://custom.packages.example.com")

@Suite(
    .serializedIfOnWindows,
    .tags(
        .Feature.Command.PackageRegistry.General,
    ),
)
struct PackageRegistryCommandTests {
    @discardableResult
    private func execute(
        _ args: [String],
        configuration: BuildConfiguration,
        packagePath: AbsolutePath? = nil,
        env: Environment? = nil,
        buildSystem: BuildSystemProvider.Kind,
    ) async throws -> (stdout: String, stderr: String) {
        var environment = env ?? [:]
        // don't ignore local packages when caching
        environment["SWIFTPM_TESTS_PACKAGECACHE"] = "1"
        return try await executeSwiftPackageRegistry(
            packagePath,
            configuration: configuration,
            extraArgs: args,
            env: environment,
            buildSystem: buildSystem,
        )
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.General,
        ),
        .requiresSwiftConcurrencySupport,
    )
    func usage() async throws {
        let stdout = try await SwiftPM.Registry.execute(["-help"]).stdout
        #expect(stdout.contains("USAGE: swift package-registry"), "got stdout: '\(stdout)'")
    }


    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.General,
        ),
        .requiresSwiftConcurrencySupport,
    )
    func seeAlso() async throws {
        let stdout = try await SwiftPM.Registry.execute(["--help"]).stdout
        #expect(stdout.contains("SEE ALSO: swift package"), "got stdout: '\(stdout)'")
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.General,
        ),
    )
    func commandDoesNotEmitDuplicateSymbols() async throws {
        let (stdout, stderr) = try await SwiftPM.Registry.execute(["--help"])
        let duplicateSymbolRegex = try #require(duplicateSymbolRegex)
        #expect(!stdout.contains(duplicateSymbolRegex))
        #expect(!stderr.contains(duplicateSymbolRegex))
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.General,
        ),
        .requiresSwiftConcurrencySupport,
    )
    func version() async throws {
        let stdout = try await SwiftPM.Registry.execute(["--version"]).stdout
        let versionRegex = try Regex(#"Swift Package Manager -( \w+ )?\d+.\d+.\d+(-\w+)?"#)
        #expect(stdout.contains(versionRegex))
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
            .Feature.Command.PackageRegistry.Unset,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func localConfiguration(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            do {
                try await execute(
                    ["set", "\(defaultRegistryBaseURL)"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["[default]"]?.dictionary?["url"]?.string == "\(defaultRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            // Set new default registry
            do {
                try await execute(
                    ["set", "\(customRegistryBaseURL)"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["[default]"]?.dictionary?["url"]?.string == "\(customRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            // Set default registry with allow-insecure-http option
            do {
                try await execute(
                    ["set", "\(customRegistryBaseURL)", "--allow-insecure-http"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["[default]"]?.dictionary?["url"]?.string == "\(customRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            // Unset default registry
            do {
                try await execute(
                    ["unset"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 0)
                #expect(json["version"] == .int(1))
            }

            // Set registry for "foo" scope
            do {
                try await execute(
                    ["set", "\(customRegistryBaseURL)", "--scope", "foo"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["foo"]?.dictionary?["url"]?.string == "\(customRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            // Set registry for "bar" scope
            do {
                try await execute(
                    ["set", "\(customRegistryBaseURL)", "--scope", "bar"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 2)
                #expect(json["registries"]?.dictionary?["foo"]?.dictionary?["url"]?.string == "\(customRegistryBaseURL)")
                #expect(json["registries"]?.dictionary?["bar"]?.dictionary?["url"]?.string == "\(customRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            // Unset registry for "foo" scope
            do {
                try await execute(
                    ["unset", "--scope", "foo"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["bar"]?.dictionary?["url"]?.string == "\(customRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            #expect(localFileSystem.exists(configurationFilePath))
        }
    }

    // TODO: Test global configuration

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func setMissingURL(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            await #expect(throws: (any Error).self) {
                try await execute(
                    ["set", "--scope", "foo"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )
            }

            #expect(!localFileSystem.exists(configurationFilePath))
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func setInvalidURL(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            await #expect(throws: (any Error).self) {
                try await execute(
                    ["set", "invalid"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )
            }

            #expect(!localFileSystem.exists(configurationFilePath))
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func setInsecureURL(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            await #expect(throws: (any Error).self) {
                try await execute(
                    ["set", "http://package.example.com"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )
            }

            #expect(!localFileSystem.exists(configurationFilePath))
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func setAllowedInsecureURL(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            try await execute(
                ["set", "http://package.example.com", "--allow-insecure-http"],
                configuration: config,
                packagePath: packageRoot,
                buildSystem: buildSystem,
            )

            #expect(localFileSystem.exists(configurationFilePath))
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func setInvalidScope(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            do {
                await #expect(throws: (any Error).self) {
                    try await execute(
                        ["set", "--scope", "_invalid_", "\(defaultRegistryBaseURL)"],
                        configuration: config,
                        packagePath: packageRoot,
                        buildSystem: buildSystem,
                    )
                }
            }

            #expect(!localFileSystem.exists(configurationFilePath))
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Set,
            .Feature.Command.PackageRegistry.Unset,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func unsetMissingEntry(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        try await fixture(name: "DependencyResolution/External/Simple") { fixturePath in
            let packageRoot = fixturePath.appending("Bar")
            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageRoot
            )

            #expect(!localFileSystem.exists(configurationFilePath))

            // Set default registry
            do {
                try await execute(
                    ["set", "\(defaultRegistryBaseURL)"],
                    configuration: config,
                    packagePath: packageRoot,
                    buildSystem: buildSystem,
                )

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["[default]"]?.dictionary?["url"]?.string == "\(defaultRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            // Unset registry for missing "baz" scope
            do {
                await #expect(throws: (any Error).self) {
                    try await execute(
                        ["unset", "--scope", "baz"],
                        configuration: config,
                        packagePath: packageRoot,
                        buildSystem: buildSystem,
                    )
                }

                let json = try JSON(data: localFileSystem.readFileContents(configurationFilePath))
                #expect(json["registries"]?.dictionary?.count == 1)
                #expect(json["registries"]?.dictionary?["[default]"]?.dictionary?["url"]?.string == "\(defaultRegistryBaseURL)")
                #expect(json["version"] == .int(1))
            }

            #expect(localFileSystem.exists(configurationFilePath))
        }
    }

    // TODO: Test example with login and password

    @Test(
        .tags(
            .TestSize.large,
        ),
        .requiresWorkingDirectorySupport,
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func archiving(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let observability = ObservabilitySystem.makeForTesting()

        let packageIdentity = PackageIdentity.plain("org.package")
        let metadataFilename = PackageRegistryCommand.Publish.metadataFilename

        // git repo
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            initGitRepo(packageDirectory)

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)

            let archivePath = try await PackageArchiver.archive(
                packageIdentity: packageIdentity,
                packageVersion: "1.3.5",
                packageDirectory: packageDirectory,
                workingDirectory: workingDirectory,
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )

            try await validatePackageArchive(at: archivePath)
            #expect(archivePath.isDescendant(of: workingDirectory))
        }

        // not a git repo
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)

            let archivePath = try await PackageArchiver.archive(
                packageIdentity: packageIdentity,
                packageVersion: "1.5.4",
                packageDirectory: packageDirectory,
                workingDirectory: workingDirectory,
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )

            try await validatePackageArchive(at: archivePath)
        }

        // canonical metadata location
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            // metadata file
            try localFileSystem.writeFileContents(
                packageDirectory.appending(component: metadataFilename),
                bytes: ""
            )

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)

            let archivePath = try await PackageArchiver.archive(
                packageIdentity: packageIdentity,
                packageVersion: "0.3.1",
                packageDirectory: packageDirectory,
                workingDirectory: workingDirectory,
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )

            let extractedPath = try await validatePackageArchive(at: archivePath)
            expectFileExists(at: extractedPath.appending(component: metadataFilename))
        }

        // git repo: untracked secrets must not end up in the published archive
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            initGitRepo(packageDirectory)

            let secretFiles = [".env", "id_rsa", "credentials.json", ".netrc"]
            for name in secretFiles {
                try localFileSystem.writeFileContents(
                    packageDirectory.appending(component: name),
                    bytes: "SECRET=leak"
                )
            }
            try localFileSystem.writeFileContents(
                packageDirectory.appending(components: "Sources", "api.key"),
                bytes: "SECRET=leak"
            )

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)

            let archivePath = try await PackageArchiver.archive(
                packageIdentity: packageIdentity,
                packageVersion: "2.0.0",
                packageDirectory: packageDirectory,
                workingDirectory: workingDirectory,
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )

            let extractedPath = try await validatePackageArchive(at: archivePath)
            for name in secretFiles {
                expectFileDoesNotExist(at: extractedPath.appending(component: name))
            }
            expectFileDoesNotExist(at: extractedPath.appending(components: "Sources", "api.key"))
        }

        // git repo: .gitattributes export-ignore must be honored
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            initGitRepo(packageDirectory)

            try localFileSystem.writeFileContents(
                packageDirectory.appending(component: ".gitattributes"),
                bytes: "secret/** export-ignore\n"
            )
            try localFileSystem.createDirectory(packageDirectory.appending(component: "secret"))
            try localFileSystem.writeFileContents(
                packageDirectory.appending(components: "secret", "data.txt"),
                bytes: "SECRET=leak"
            )
            let repo = GitRepository(path: packageDirectory)
            try repo.stageEverything()
            try repo.commit(message: "add secret dir with export-ignore")

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)

            let archivePath = try await PackageArchiver.archive(
                packageIdentity: packageIdentity,
                packageVersion: "2.1.0",
                packageDirectory: packageDirectory,
                workingDirectory: workingDirectory,
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )

            let extractedPath = try await validatePackageArchive(at: archivePath)
            // `git archive` honors `export-ignore` for the file contents but still emits an
            // empty directory entry for `secret/`, so only its contents must be excluded.
            expectFileDoesNotExist(at: extractedPath.appending(components: "secret", "data.txt"))
            let secretDirectory = extractedPath.appending(component: "secret")
            if localFileSystem.isDirectory(secretDirectory) {
                #expect(try localFileSystem.getDirectoryContents(secretDirectory).isEmpty)
            }
        }

        // non-git package: common secret filenames must be filtered (top-level + nested)
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()

            let secretFiles = [".env", "id_rsa", "credentials.json", ".netrc"]
            for name in secretFiles {
                try localFileSystem.writeFileContents(
                    packageDirectory.appending(component: name),
                    bytes: "SECRET=leak"
                )
            }
            try localFileSystem.writeFileContents(
                packageDirectory.appending(components: "Sources", "api.key"),
                bytes: "SECRET=leak"
            )

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)

            let archivePath = try await PackageArchiver.archive(
                packageIdentity: packageIdentity,
                packageVersion: "2.2.0",
                packageDirectory: packageDirectory,
                workingDirectory: workingDirectory,
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )

            let extractedPath = try await validatePackageArchive(at: archivePath)
            for name in secretFiles {
                expectFileDoesNotExist(at: extractedPath.appending(component: name))
            }
            expectFileDoesNotExist(at: extractedPath.appending(components: "Sources", "api.key"))
        }

        @discardableResult
        func validatePackageArchive(at archivePath: AbsolutePath) async throws -> AbsolutePath {
            expectFileExists(at: archivePath)
            let archiver = UniversalArchiver(localFileSystem)
            let extractPath = archivePath.parentDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(extractPath)
            try await archiver.extract(from: archivePath, to: extractPath)
            try localFileSystem.stripFirstLevel(of: extractPath)
            expectFileExists(at: extractPath.appending("Package.swift"))
            return extractPath
        }
    }

    @Test(
        .tags(
            .TestSize.large,
        ),
        .requiresWorkingDirectorySupport,
        arguments: [nil, "LICENSE", "LICENSE.md", "licence.txt", "COPYING"],
    )
    func archivingWarnsWhenLicenseIsMissing(licenseFilename: String?) async throws {
        let observability = ObservabilitySystem.makeForTesting()

        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .library,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            if let licenseFilename {
                try localFileSystem.writeFileContents(
                    packageDirectory.appending(component: licenseFilename),
                    bytes: "MIT"
                )
            }
            initGitRepo(packageDirectory)

            _ = try await PackageArchiver.archive(
                packageIdentity: .plain("org.package"),
                packageVersion: "1.0.0",
                packageDirectory: packageDirectory,
                workingDirectory: temporaryDirectory.appending(component: UUID().uuidString),
                workingFilesToCopy: [],
                cancellator: .none,
                observabilityScope: observability.topScope
            )
        }

        guard licenseFilename == nil else {
            expectNoDiagnostics(observability.diagnostics)
            return
        }
        try expectDiagnostics(observability.diagnostics) { result in
            result.check(
                diagnostic: "no license file (LICENSE, LICENCE or COPYING) found at the root of the package",
                severity: .warning
            )
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Publish,
        ),
        .requiresWorkingDirectorySupport,
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func publishingToHTTPRegistry(
        buildSystem: BuildSystemProvider.Kind,
    ) throws {
        let config = BuildConfiguration.debug


        let packageIdentity = "test.my-package"
        let version = "0.1.0"
        let registryURL = "http://packages.example.com"

        _ = try withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            await #expect(throws: (any Error).self) {
                try await executeSwiftPackageRegistry(
                    packageDirectory,
                    configuration: config,
                    extraArgs: [
                        "publish",
                        packageIdentity,
                        version,
                        "--url=\(registryURL)",
                        "--scratch-directory=\(workingDirectory.pathString)",
                        "--dry-run",
                    ],
                    buildSystem: buildSystem,
                )
            }
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Publish,
        ),
        .requiresWorkingDirectorySupport,
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func publishingToAllowedHTTPRegistry(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        let packageIdentity = "test.my-package"
        let version = "0.1.0"
        let registryURL = "http://packages.example.com"

        // with no authentication configured for registry
        _ = try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--allow-insecure-http",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )
        }

        // with authentication configured for registry
        _ = try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            let configurationFilePath = AbsolutePath(
                ".swiftpm/configuration/registries.json",
                relativeTo: packageDirectory
            )

            try localFileSystem.createDirectory(configurationFilePath.parentDirectory, recursive: true)
            var configuration = RegistryConfiguration()
            try configuration.add(authentication: .init(type: .basic), for: URL(registryURL))
            try localFileSystem.writeFileContents(configurationFilePath, data: JSONEncoder().encode(configuration))

            await #expect(throws: (any Error).self) {
                try await executeSwiftPackageRegistry(
                    packageDirectory,
                    configuration: config,
                    extraArgs: [
                        "publish",
                        packageIdentity,
                        version,
                        "--url=\(registryURL)",
                        "--scratch-directory=\(workingDirectory.pathString)",
                        "--allow-insecure-http",
                        "--dry-run",
                    ],
                    buildSystem: buildSystem,
                )
            }
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Publish,
        ),
        .requiresWorkingDirectorySupport,
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func publishingWithOIDCTokenRequestsPublishToken(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let (packageDirectory, workingDirectory) = try makePublishablePackage(in: temporaryDirectory)

            let error = await #expect(throws: SwiftPMError.self) {
                try await executeSwiftPackageRegistry(
                    packageDirectory,
                    extraArgs: [
                        "publish",
                        "test.my-package",
                        "0.1.0",
                        "--url=https://127.0.0.1:1",
                        "--scratch-directory=\(workingDirectory.pathString)",
                    ],
                    env: ["SWIFT_OIDC_TOKEN": "oidc"],
                    buildSystem: buildSystem,
                )
            }
            guard case SwiftPMError.executionFailure(_, _, let stderr) = try #require(error) else {
                Issue.record("Incorrect error was raised.")
                return
            }
            #expect(stderr.contains("failed requesting a publish token"))
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Publish,
        ),
        .requiresWorkingDirectorySupport,
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func publishingWithOIDCTokenRefusesHTTPRegistry(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        try await withTemporaryDirectory { temporaryDirectory in
            let (packageDirectory, workingDirectory) = try makePublishablePackage(in: temporaryDirectory)

            let error = await #expect(throws: SwiftPMError.self) {
                try await executeSwiftPackageRegistry(
                    packageDirectory,
                    extraArgs: [
                        "publish",
                        "test.my-package",
                        "0.1.0",
                        "--url=http://packages.example.com",
                        "--scratch-directory=\(workingDirectory.pathString)",
                        "--allow-insecure-http",
                        "--dry-run",
                    ],
                    env: ["SWIFT_OIDC_TOKEN": "oidc"],
                    buildSystem: buildSystem,
                )
            }
            guard case SwiftPMError.executionFailure(_, _, let stderr) = try #require(error) else {
                Issue.record("Incorrect error was raised.")
                return
            }
            #expect(stderr.contains("insecure HTTP URL: http://packages.example.com"))
        }
    }

    @Test(
        .tags(
            .TestSize.small,
            .Feature.Command.PackageRegistry.Publish,
        ),
    )
    func publishTokenIsSentAsBearerEvenWhenRegistryUsesBasicAuth() async throws {
        let registryURL = URL("https://packages.example.com")
        let publishToken = "publish-\(UUID().uuidString)"
        var storedConfiguration = RegistryConfiguration()
        try storedConfiguration.add(authentication: .init(type: .basic), for: registryURL)

        let sentAuthorization = SendableBox<[String]>([])
        let httpClient = HTTPClient(implementation: { request, _ in
            await sentAuthorization.set(request.headers.get("Authorization"))
            return .init(statusCode: 201, headers: .init([.init(name: "Content-Version", value: "1")]))
        })

        let authorization = try PackageRegistryCommand.Publish.authorization(
            publishToken: publishToken,
            registryURL: registryURL,
            configuration: storedConfiguration
        )
        let registryClient = RegistryClient(
            configuration: authorization.configuration,
            fingerprintStorage: .none,
            fingerprintCheckingMode: .strict,
            skipSignatureValidation: false,
            signingEntityStorage: .none,
            signingEntityCheckingMode: .strict,
            authorizationProvider: authorization.provider,
            customHTTPClient: httpClient,
            delegate: .none,
            checksumAlgorithm: MockHashAlgorithm()
        )

        try await withTemporaryDirectory { temporaryDirectory in
            let archivePath = temporaryDirectory.appending("archive.zip")
            try localFileSystem.writeFileContents(archivePath, string: "archive")
            _ = try await registryClient.publish(
                registryURL: registryURL,
                packageIdentity: .plain("mona.LinkedList"),
                packageVersion: Version(1, 0, 0),
                packageArchive: archivePath,
                packageMetadata: .none,
                signature: .none,
                metadataSignature: .none,
                signatureFormat: .none,
                fileSystem: localFileSystem,
                observabilityScope: ObservabilitySystem.NOOP
            )
        }

        #expect(await sentAuthorization.value == ["Bearer \(publishToken)"])
    }

    private func makePublishablePackage(
        in temporaryDirectory: AbsolutePath
    ) throws -> (packageDirectory: AbsolutePath, workingDirectory: AbsolutePath) {
        let packageDirectory = temporaryDirectory.appending("MyPackage")
        try localFileSystem.createDirectory(packageDirectory)
        try InitPackage(
            name: "MyPackage",
            packageType: .executable,
            destinationPath: packageDirectory,
            fileSystem: localFileSystem
        ).writePackageStructure()

        let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
        try localFileSystem.createDirectory(workingDirectory)
        return (packageDirectory, workingDirectory)
    }

    @Test(
        .requiresWorkingDirectorySupport,
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Publish,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func publishingUnsignedPackage(
        buildSystem: BuildSystemProvider.Kind,
    ) throws {
        let config = BuildConfiguration.debug
        let packageIdentity = "test.my-package"
        let version = "0.1.0"
        let registryURL = "https://packages.example.com"

        // custom metadata path
        _ = try withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            let metadataPath = temporaryDirectory.appending("metadata.json")
            try localFileSystem.writeFileContents(metadataPath, string: "{}")

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--metadata-path=\(metadataPath.pathString)",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )

            let archivePath = workingDirectory.appending("\(packageIdentity)-\(version).zip")

            // manifest should not be signed
            let manifest = try localFileSystem.readFileContents(packageDirectory.appending("Package.swift")).contents
            try await validateManifest(
                manifestFile: "Package.swift",
                in: archivePath,
                manifestContent: manifest
            )
        }

        // canonical metadata path
        _ = try withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            let metadataPath = packageDirectory.appending(PackageRegistryCommand.Publish.metadataFilename)
            try localFileSystem.writeFileContents(metadataPath, string: "{}")

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )

            let archivePath = workingDirectory.appending("\(packageIdentity)-\(version).zip")

            // manifest should not be signed
            let manifest = try localFileSystem.readFileContents(packageDirectory.appending("Package.swift")).contents
            try await validateManifest(
                manifestFile: "Package.swift",
                in: archivePath,
                manifestContent: manifest
            )
        }

        // no metadata
        _ = try withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()
            expectFileExists(at: packageDirectory.appending("Package.swift"))

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )

            let archivePath = workingDirectory.appending("\(packageIdentity)-\(version).zip")

            // manifest should not be signed
            let manifest = try localFileSystem.readFileContents(packageDirectory.appending("Package.swift")).contents
            try await validateManifest(
                manifestFile: "Package.swift",
                in: archivePath,
                manifestContent: manifest
            )
        }

        @Sendable
        func validateManifest(
            manifestFile: String,
            in archivePath: AbsolutePath,
            manifestContent: [UInt8]
        ) async throws {
            expectFileExists(at: archivePath)
            let archiver = UniversalArchiver(localFileSystem)
            let extractPath = archivePath.parentDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(extractPath)
            try await archiver.extract(from: archivePath, to: extractPath)
            try localFileSystem.stripFirstLevel(of: extractPath)

            let manifestInArchive = try localFileSystem.readFileContents(extractPath.appending(manifestFile)).contents
            #expect(manifestInArchive == manifestContent)
        }
    }

    @Test(
        .requiresWorkingDirectorySupport,
        .requiresSwiftConcurrencySupport,
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Publish,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    @available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
    func publishingSignedPackage(
        buildSystem: BuildSystemProvider.Kind,
    ) async throws {
        let config = BuildConfiguration.debug
        let observabilityScope = ObservabilitySystem.makeForTesting().topScope

        let packageIdentity = "test.my-package"
        let version = "0.1.0"
        let registryURL = "https://packages.example.com"
        let signatureFormat = SignatureFormat.cms_1_0_0

        // custom metadata path
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()

            let manifestPath = packageDirectory.appending("Package.swift")
            expectFileExists(at: manifestPath)

            let versionSpecificManifestPath = packageDirectory.appending("Package@swift-\(ToolsVersion.current).swift")
            try localFileSystem.copy(from: manifestPath, to: versionSpecificManifestPath)

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            let metadataPath = temporaryDirectory.appending("metadata.json")
            try localFileSystem.writeFileContents(metadataPath, string: "{}")

            let certificatePath = temporaryDirectory.appending(component: "certificate.cer")
            let intermediateCertificatePath = temporaryDirectory.appending(component: "intermediate.cer")
            let privateKeyPath = temporaryDirectory.appending(component: "private-key.p8")

            try fixture(name: "Signing") { fixturePath in
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "Test_ec.cer"),
                    to: certificatePath
                )
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "Test_ec_key.p8"),
                    to: privateKeyPath
                )
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "TestIntermediateCA.cer"),
                    to: intermediateCertificatePath
                )
            }

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--metadata-path=\(metadataPath.pathString)",
                    "--private-key-path=\(privateKeyPath.pathString)",
                    "--cert-chain-paths=\(certificatePath.pathString)",
                    "\(intermediateCertificatePath.pathString)",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )

            // Validate signatures
            var verifierConfiguration = VerifierConfiguration()
            verifierConfiguration.trustedRoots = try getRoots()

            // archive signature
            let archivePath = workingDirectory.appending("\(packageIdentity)-\(version).zip")
            let archive = try localFileSystem.readFileContents(archivePath).contents
            let signaturePath = workingDirectory.appending("\(packageIdentity)-\(version).sig")
            let signature = try localFileSystem.readFileContents(signaturePath).contents
            try await self.validateSignature(
                signature: signature,
                content: archive,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            // metadata signature
            let metadata = try localFileSystem.readFileContents(metadataPath).contents
            let metadataSignaturePath = workingDirectory.appending("\(packageIdentity)-\(version)-metadata.sig")
            let metadataSignature = try localFileSystem.readFileContents(metadataSignaturePath).contents
            try await self.validateSignature(
                signature: metadataSignature,
                content: metadata,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            // manifest signatures
            let manifest = try localFileSystem.readFileContents(manifestPath).contents
            try await self.validateSignedManifest(
                manifestFile: "Package.swift",
                in: archivePath,
                manifestContent: manifest,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            let versionSpecificManifest = try localFileSystem.readFileContents(versionSpecificManifestPath).contents
            try await self.validateSignedManifest(
                manifestFile: "Package@swift-\(ToolsVersion.current).swift",
                in: archivePath,
                manifestContent: versionSpecificManifest,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )
        }

        // canonical metadata path
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()

            let manifestPath = packageDirectory.appending("Package.swift")
            expectFileExists(at: manifestPath)

            let versionSpecificManifestPath = packageDirectory.appending("Package@swift-\(ToolsVersion.current).swift")
            try localFileSystem.copy(from: manifestPath, to: versionSpecificManifestPath)

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            let metadataPath = packageDirectory.appending(PackageRegistryCommand.Publish.metadataFilename)
            try localFileSystem.writeFileContents(metadataPath, string: "{}")

            let certificatePath = temporaryDirectory.appending(component: "certificate.cer")
            let intermediateCertificatePath = temporaryDirectory.appending(component: "intermediate.cer")
            let privateKeyPath = temporaryDirectory.appending(component: "private-key.p8")

            try fixture(name: "Signing") { fixturePath in
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "Test_ec.cer"),
                    to: certificatePath
                )
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "Test_ec_key.p8"),
                    to: privateKeyPath
                )
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "TestIntermediateCA.cer"),
                    to: intermediateCertificatePath
                )
            }

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--private-key-path=\(privateKeyPath.pathString)",
                    "--cert-chain-paths=\(certificatePath.pathString)",
                    "\(intermediateCertificatePath.pathString)",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )

            // Validate signatures
            var verifierConfiguration = VerifierConfiguration()
            verifierConfiguration.trustedRoots = try getRoots()

            // archive signature
            let archivePath = workingDirectory.appending("\(packageIdentity)-\(version).zip")
            let archive = try localFileSystem.readFileContents(archivePath).contents
            let signaturePath = workingDirectory.appending("\(packageIdentity)-\(version).sig")
            let signature = try localFileSystem.readFileContents(signaturePath).contents
            try await self.validateSignature(
                signature: signature,
                content: archive,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            // metadata signature
            let metadata = try localFileSystem.readFileContents(metadataPath).contents
            let metadataSignaturePath = workingDirectory.appending("\(packageIdentity)-\(version)-metadata.sig")
            let metadataSignature = try localFileSystem.readFileContents(metadataSignaturePath).contents
            try await self.validateSignature(
                signature: metadataSignature,
                content: metadata,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            // manifest signatures
            let manifest = try localFileSystem.readFileContents(manifestPath).contents
            try await self.validateSignedManifest(
                manifestFile: "Package.swift",
                in: archivePath,
                manifestContent: manifest,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            let versionSpecificManifest = try localFileSystem.readFileContents(versionSpecificManifestPath).contents
            try await self.validateSignedManifest(
                manifestFile: "Package@swift-\(ToolsVersion.current).swift",
                in: archivePath,
                manifestContent: versionSpecificManifest,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )
        }

        // no metadata
        try await withTemporaryDirectory { temporaryDirectory in
            let packageDirectory = temporaryDirectory.appending("MyPackage")
            try localFileSystem.createDirectory(packageDirectory)

            let initPackage = try InitPackage(
                name: "MyPackage",
                packageType: .executable,
                destinationPath: packageDirectory,
                fileSystem: localFileSystem
            )
            try initPackage.writePackageStructure()

            let manifestPath = packageDirectory.appending("Package.swift")
            expectFileExists(at: manifestPath)

            let versionSpecificManifestPath = packageDirectory.appending("Package@swift-\(ToolsVersion.current).swift")
            try localFileSystem.copy(from: manifestPath, to: versionSpecificManifestPath)

            let workingDirectory = temporaryDirectory.appending(component: UUID().uuidString)
            try localFileSystem.createDirectory(workingDirectory)

            let certificatePath = temporaryDirectory.appending(component: "certificate.cer")
            let intermediateCertificatePath = temporaryDirectory.appending(component: "intermediate.cer")
            let privateKeyPath = temporaryDirectory.appending(component: "private-key.p8")

            try fixture(name: "Signing") { fixturePath in
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "Test_ec.cer"),
                    to: certificatePath
                )
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "Test_ec_key.p8"),
                    to: privateKeyPath
                )
                try localFileSystem.copy(
                    from: fixturePath.appending(components: "Certificates", "TestIntermediateCA.cer"),
                    to: intermediateCertificatePath
                )
            }

            try await executeSwiftPackageRegistry(
                packageDirectory,
                configuration: config,
                extraArgs: [
                    "publish",
                    packageIdentity,
                    version,
                    "--url=\(registryURL)",
                    "--scratch-directory=\(workingDirectory.pathString)",
                    "--private-key-path=\(privateKeyPath.pathString)",
                    "--cert-chain-paths=\(certificatePath.pathString)",
                    "\(intermediateCertificatePath.pathString)",
                    "--dry-run",
                ],
                buildSystem: buildSystem,
            )

            // Validate signatures
            var verifierConfiguration = VerifierConfiguration()
            verifierConfiguration.trustedRoots = try getRoots()

            // archive signature
            let archivePath = workingDirectory.appending("\(packageIdentity)-\(version).zip")
            let archive = try localFileSystem.readFileContents(archivePath).contents
            let signaturePath = workingDirectory.appending("\(packageIdentity)-\(version).sig")
            let signature = try localFileSystem.readFileContents(signaturePath).contents
            try await self.validateSignature(
                signature: signature,
                content: archive,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            // no metadata so no signature
            #expect(!localFileSystem
                .exists(workingDirectory.appending("\(packageIdentity)-\(version)-metadata.sig")))

            // manifest signatures
            let manifest = try localFileSystem.readFileContents(manifestPath).contents
            try await self.validateSignedManifest(
                manifestFile: "Package.swift",
                in: archivePath,
                manifestContent: manifest,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )

            let versionSpecificManifest = try localFileSystem.readFileContents(versionSpecificManifestPath).contents
            try await self.validateSignedManifest(
                manifestFile: "Package@swift-\(ToolsVersion.current).swift",
                in: archivePath,
                manifestContent: versionSpecificManifest,
                format: signatureFormat,
                verifierConfiguration: verifierConfiguration,
                observabilityScope: observabilityScope
            )
        }
    }

    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Login,
        ),
    )
    func loginRequiresHTTPS() async {
        let registryURL = URL(string: "http://packages.example.com")!

        await #expect(throws: (any Error).self) {
            try await SwiftPM.Registry.execute(["login", "--url", registryURL.absoluteString])
        }
    }

    #if !os(Windows)
    // Regression test for https://github.com/swiftlang/swift-package-manager/issues/9915: --token-file must accept non-regular files (FIFOs,
    // /dev/stdin) after TSC switched readFileContents to Data(contentsOf:), which rejects them.
    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Login,
        ),
        .issue("https://github.com/swiftlang/swift-package-manager/issues/9915", relationship: .verifies),
    )
    func tokenFileAcceptsNonRegularFile() async throws {
        try await withTemporaryDirectory { tmpDir in
            let fifoPath = tmpDir.appending("token.fifo")

            let rc = mkfifo(fifoPath.pathString, 0o600)
            guard rc == 0 else {
                Issue.record("mkfifo failed: \(String(cString: strerror(errno)))")
                return
            }

            // FIFOs block open(2) until both ends are open, so write from a concurrent task.
            let token = "test-registry-token"
            let writeTask = Task.detached {
                let fd = open(fifoPath.pathString, O_WRONLY)
                guard fd >= 0 else { return }
                defer { close(fd) }
                _ = token.withCString { ptr in write(fd, ptr, strlen(ptr)) }
            }
            defer { writeTask.cancel() }

            // The login will fail (no real registry), but must NOT fail reading the FIFO.
            let result = try await SwiftPM.Registry.execute(
                [
                    "login",
                    "--url", "https://nonexistent.registry.invalid",
                    "--token-file", fifoPath.pathString,
                    "--no-confirm",
                ],
                throwIfCommandFails: false
            )

            let combinedOutput = result.stdout + result.stderr
            #expect(
                !combinedOutput.contains("invalid access to"),
                "Login failed reading the FIFO — regression of https://github.com/swiftlang/swift-package-manager/issues/9915. Output: \(combinedOutput)"
            )
        }
    }
    #endif

    struct LogingUrlData {
        let loginApiPath: String?
        let expectedComponent: String
    }
    @Test(
        .tags(
            .TestSize.large,
            .Feature.Command.PackageRegistry.Login,
        ),
        arguments: [
            LogingUrlData(loginApiPath: nil, expectedComponent: "login"),
            LogingUrlData(loginApiPath: "/secret-sign-in", expectedComponent: "secret-sign-in"),
        ], [
            "https://packages.example.com",
            // "https://packages.example.com:8081",
        ]
    )
    func createLoginURL(
        data: LogingUrlData,
        registryUrl: String,
    ) async throws {
        let registryURL = try #require(URL(string: registryUrl), "Failed to instantiate registry URL")

        let actualUrl =  try PackageRegistryCommand.Login.loginURL(from: registryURL, loginAPIPath: data.loginApiPath)
        let actualString =  actualUrl.absoluteString

        #expect(actualString == "\(registryUrl)/\(data.expectedComponent)")
    }

    enum ExpectedValidationError {
        case insecureHTTP
        case invalidURL

        func matches(_ error: any Error, url: URL) -> Bool {
            switch self {
            case .insecureHTTP:
                guard case PackageRegistryCommand.ValidationError.insecureHTTP(let thrownURL) = error else {
                    return false
                }
                return thrownURL == url
            case .invalidURL:
                guard case PackageRegistryCommand.ValidationError.invalidURL(let thrownURL) = error else {
                    return false
                }
                return thrownURL == url
            }
        }
    }

    struct RegistryURLValidationData {
        let url: String
        let allowHTTP: Bool
        let expectedError: ExpectedValidationError?
    }

    @Test(
        .tags(
            .TestSize.small,
        ),
        arguments: [
            RegistryURLValidationData(url: "https://packages.example.com", allowHTTP: false, expectedError: nil),
            RegistryURLValidationData(url: "https://packages.example.com", allowHTTP: true, expectedError: nil),
            RegistryURLValidationData(url: "http://packages.example.com", allowHTTP: true, expectedError: nil),
            RegistryURLValidationData(url: "http://packages.example.com", allowHTTP: false, expectedError: .insecureHTTP),
            RegistryURLValidationData(url: "ssh://packages.example.com", allowHTTP: false, expectedError: .invalidURL),
            RegistryURLValidationData(url: "ftp://packages.example.com", allowHTTP: true, expectedError: .invalidURL),
        ]
    )
    func validateRegistryURL(data: RegistryURLValidationData) throws {
        let url = try #require(URL(string: data.url), "Failed to instantiate registry URL")

        guard let expectedError = data.expectedError else {
            try url.validateRegistryURL(allowHTTP: data.allowHTTP)
            return
        }

        #expect {
            try url.validateRegistryURL(allowHTTP: data.allowHTTP)
        } throws: { error in
            expectedError.matches(error, url: url)
        }
    }

    private func getRoots() throws -> [[UInt8]] {
        try fixture(name: "Signing") { fixturePath in
            let rootCA = try localFileSystem
                .readFileContents(fixturePath.appending(components: "Certificates", "TestRootCA.cer")).contents
            return [rootCA]
        }
    }

    private func validateSignature(
        signature: [UInt8],
        content: [UInt8],
        format: SignatureFormat = .cms_1_0_0,
        verifierConfiguration: VerifierConfiguration,
        observabilityScope: ObservabilityScope
    ) async throws {
        let signatureStatus = try await SignatureProvider.status(
            signature: signature,
            content: content,
            format: format,
            verifierConfiguration: verifierConfiguration,
            observabilityScope: observabilityScope
        )
        guard case .valid = signatureStatus else {
            Issue.record("Expected signature status to be .valid but got \(signatureStatus)")
            return
        }
    }

    private func validateSignedManifest(
        manifestFile: String,
        in archivePath: AbsolutePath,
        manifestContent: [UInt8],
        format: SignatureFormat = .cms_1_0_0,
        verifierConfiguration: VerifierConfiguration,
        observabilityScope: ObservabilityScope
    ) async throws {
        expectFileExists(at: archivePath)
        let archiver = UniversalArchiver(localFileSystem)
        let extractPath = archivePath.parentDirectory.appending(component: UUID().uuidString)
        try localFileSystem.createDirectory(extractPath)
        try await archiver.extract(from: archivePath, to: extractPath)
        try localFileSystem.stripFirstLevel(of: extractPath)

        let manifestSignature = try ManifestSignatureParser.parse(
            manifestPath: extractPath.appending(manifestFile),
            fileSystem: localFileSystem
        )
        #expect(manifestSignature != nil)
        #expect(manifestSignature!.contents == manifestContent)
        let signature = manifestSignature!.signature
        try await self.validateSignature(
            signature: signature,
            content: manifestContent,
            format: format,
            verifierConfiguration: verifierConfiguration,
            observabilityScope: observabilityScope
        )
    }
}

@Suite struct PackageRegistrySearchTests {
    @Test func helpListsSearchSubcommand() async throws {
        let stdout = try await SwiftPM.Registry.execute(["--help"]).stdout
        #expect(stdout.contains("search"), "expected 'search' subcommand in help output, got: \(stdout)")
    }

    @Test func searchHelpReferencesQualifiers() async throws {
        let stdout = try await SwiftPM.Registry.execute(["search", "--help"]).stdout
        #expect(stdout.contains("--limit"))
        #expect(stdout.contains("--offset"))
        #expect(stdout.contains("--registry"))
        #expect(stdout.contains("--json"))
    }

    @Test(arguments: [
        (["--limit", "0"], "--limit must be at least 1"),
        // `--offset -1` fails at parsing because `-1` looks like a flag; `=` reaches validation.
        (["--offset=-1"], "--offset must not be negative"),
    ])
    func searchRejectsOutOfRangePaging(_ arguments: [String], expectedMessage: String) async throws {
        let error = await #expect(throws: SwiftPMError.self) {
            try await SwiftPM.Registry.execute(["search", "networking"] + arguments)
        }
        guard case .executionFailure(_, _, let stderr) = error else {
            Issue.record("unexpected error: \(String(describing: error))")
            return
        }
        #expect(stderr.contains(expectedMessage), "got: \(stderr)")
    }

    @Test func searchLeavesUpperLimitToTheRegistry() throws {
        let search = try PackageRegistryCommand.Search.parse(["networking", "--limit", "500"])
        #expect(search.limit == 500)
    }

    @Test func interleavingRoundRobinsAcrossRegistries() {
        let registryA = Registry(url: URL("https://a.example.com"), supportsAvailability: true)
        let registryB = Registry(url: URL("https://b.example.com"), supportsAvailability: true)
        let resultsA = RegistryClient.SearchResults(
            results: [
                .init(identity: "a.one"),
                .init(identity: "a.two"),
                .init(identity: "a.three"),
            ],
            total: 3,
            offset: 0,
            limit: 20
        )
        let resultsB = RegistryClient.SearchResults(
            results: [
                .init(identity: "b.one"),
                .init(identity: "b.two"),
            ],
            total: 2,
            offset: 0,
            limit: 20
        )

        let interleaved = PackageRegistryCommand.Search.interleavePairs([
            (registryA, resultsA),
            (registryB, resultsB),
        ])

        #expect(interleaved.map(\.result.identity) == ["a.one", "b.one", "a.two", "b.two", "a.three"])
        #expect(interleaved.map(\.registry.url.host) == ["a.example.com", "b.example.com", "a.example.com", "b.example.com", "a.example.com"])
    }

    @Test func pagingReportsLimitTheRegistryClampedTo() {
        let registry = Registry(url: URL("https://a.example.com"), supportsAvailability: true)
        let results = RegistryClient.SearchResults(results: [], total: 4, offset: 0, limit: 100)

        let paging = PackageRegistryCommand.Search.reportedPaging([(registry, results)])

        #expect(paging.limit == 100)
    }

    @Test func pagingReportsLargestLimitAcrossRegistries() {
        let registryA = Registry(url: URL("https://a.example.com"), supportsAvailability: true)
        let registryB = Registry(url: URL("https://b.example.com"), supportsAvailability: true)
        let resultsA = RegistryClient.SearchResults(results: [], total: 0, offset: 0, limit: 100)
        let resultsB = RegistryClient.SearchResults(results: [], total: 0, offset: 0, limit: 50)

        let paging = PackageRegistryCommand.Search.reportedPaging([(registryB, resultsB), (registryA, resultsA)])

        #expect(paging.limit == 100)
    }

    @Test func pagingReportsOffsetFromResults() {
        let registry = Registry(url: URL("https://a.example.com"), supportsAvailability: true)
        let results = RegistryClient.SearchResults(results: [], total: 40, offset: 30, limit: 10)

        let paging = PackageRegistryCommand.Search.reportedPaging([(registry, results)])

        #expect(paging.offset == 30)
    }
}
