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

import Basics
import Foundation
import PackageGraph
import PackageLoading
import PackageModel
import SPMBuildCore
@testable import SwiftBuildSupport
import Testing
import _InternalTestSupport

@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly) import PackageGraph

@Suite
struct PIFCacheKeyTests {
    private static let sourceFile = "/MyPkg/Sources/MyLib/lib.swift"
    private static let environment: Environment = ["PATH": "/usr/bin:/bin", "HOME": "/home/user"]

    private func cacheKey(
        sourceFiles: [String] = [Self.sourceFile],
        buildParameters: BuildParameters = mockBuildParameters(destination: .host, buildSystemKind: .swiftbuild),
        builderParameters: (PIFBuilderParameters) -> PIFBuilderParameters = { $0 },
        environment: Environment = Self.environment
    ) async throws -> PIFCacheKey {
        let fileSystem = InMemoryFileSystem(emptyFiles: sourceFiles)
        let observability = ObservabilitySystem.makeForTesting()
        let graph = try loadModulesGraph(
            fileSystem: fileSystem,
            manifests: [
                Manifest.createRootManifest(
                    displayName: "MyPkg",
                    path: "/MyPkg",
                    toolsVersion: .v5_9,
                    targets: [try TargetDescription(name: "MyLib")]
                ),
            ],
            observabilityScope: observability.topScope
        )
        #expect(observability.diagnostics.isEmpty)

        let pifBuilder = PIFBuilder(
            graph: graph,
            parameters: builderParameters(
                try PIFBuilderParameters.constructDefaultParametersForTesting(
                    temporaryDirectory: AbsolutePath.root.appending("tmp"),
                    addLocalRpaths: .always
                )
            ),
            fileSystem: fileSystem,
            observabilityScope: observability.topScope
        )
        return try await pifBuilder.cacheKey(
            buildParameters: PIFRelevantBuildParameters(buildParameters),
            environment: environment
        )
    }

    @Test
    func keyIsTheSameForTheSameInputs() async throws {
        let first = try await self.cacheKey()
        let second = try await self.cacheKey()
        #expect(first == second)
    }

    @Test
    func keyIgnoresBuildParametersThePIFDoesNotDependOn() async throws {
        var buildParameters = mockBuildParameters(
            destination: .host,
            buildSystemKind: .swiftbuild,
            numberOfWorkers: 7
        )
        buildParameters.outputParameters.isVerbose = true
        buildParameters.outputParameters.isColorized = true

        let first = try await self.cacheKey()
        let second = try await self.cacheKey(buildParameters: buildParameters)
        #expect(first == second)
    }

    @Test
    func keyChangesWithTheConfiguration() async throws {
        let debug = try await self.cacheKey(
            buildParameters: mockBuildParameters(destination: .host, config: .debug, buildSystemKind: .swiftbuild)
        )
        let release = try await self.cacheKey(
            buildParameters: mockBuildParameters(destination: .host, config: .release, buildSystemKind: .swiftbuild)
        )
        #expect(debug != release)
    }

    @Test
    func keyChangesWhenASourceFileIsAdded() async throws {
        let before = try await self.cacheKey()
        let after = try await self.cacheKey(sourceFiles: [Self.sourceFile, "/MyPkg/Sources/MyLib/added.swift"])
        #expect(before != after)
    }

    @Test
    func keyChangesWithTheBuilderParameters() async throws {
        let original = try await self.cacheKey()
        let withoutLocalRpaths = try await self.cacheKey(builderParameters: { $0.with(addLocalRpaths: .never) })
        let withFileRule = try await self.cacheKey(builderParameters: {
            $0.with(additionalFileRules: [FileRuleDescription(rule: .header, toolsVersion: .v5_9, fileTypes: ["inc"])])
        })
        #expect(original != withoutLocalRpaths)
        #expect(original != withFileRule)
        #expect(withoutLocalRpaths != withFileRule)
    }

    @Test
    func keyIgnoresBuilderParametersThePIFDoesNotDependOn() async throws {
        let first = try await self.cacheKey(builderParameters: { $0.with(pluginCompilationWorkers: 1) })
        let second = try await self.cacheKey(builderParameters: { $0.with(pluginCompilationWorkers: 7) })
        #expect(first == second)
    }

    /// CI systems set variables like these that differ in every job or step, which mustn't stop a later job from using
    /// the PIF that an earlier one cached.
    @Test
    func keyIgnoresEnvironmentVariablesThePIFDoesNotDependOn() async throws {
        var buildJobEnvironment = Self.environment
        buildJobEnvironment["CI_JOB_ID"] = "1"
        var testJobEnvironment = Self.environment
        testJobEnvironment["CI_JOB_ID"] = "2"
        testJobEnvironment["GITHUB_OUTPUT"] = "/home/runner/work/_temp/_runner_file_commands/set_output_1234"
        testJobEnvironment["HOME"] = "/home/runner"

        let buildJob = try await self.cacheKey(environment: buildJobEnvironment)
        let testJob = try await self.cacheKey(environment: testJobEnvironment)
        #expect(buildJob == testJob)
    }

    @Test(arguments: ["PATH", "PKG_CONFIG_PATH", "PKG_CONFIG_SYSROOT_DIR"])
    func keyChangesWithEnvironmentVariablesThePIFDependsOn(variable: String) async throws {
        var changedEnvironment = Self.environment
        changedEnvironment[EnvironmentKey(variable)] = "/changed"

        let original = try await self.cacheKey()
        let changed = try await self.cacheKey(environment: changedEnvironment)
        #expect(original != changed)
    }

    @Test
    func fileRuleEncodesItsFileTypesInOrder() throws {
        let rule = FileRuleDescription(rule: .compile, toolsVersion: .v5_9, fileTypes: ["mm", "c", "cpp", "m"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(rule), as: UTF8.self)
        #expect(json.contains(#""fileTypes":["c","cpp","m","mm"]"#))
    }
}

extension PIFBuilderParameters {
    /// A copy of these parameters with some of them changed.
    fileprivate func with(
        pluginCompilationWorkers: UInt32? = nil,
        additionalFileRules: [FileRuleDescription]? = nil,
        addLocalRpaths: PackagePIFBuilder.AddLocalRpaths? = nil
    ) -> Self {
        Self(
            isPackageAccessModifierSupported: self.keyed.isPackageAccessModifierSupported,
            enableTestability: self.keyed.enableTestability,
            shouldCreateDylibForDynamicProducts: self.keyed.shouldCreateDylibForDynamicProducts,
            materializeStaticArchiveProductsForRootPackages: self.keyed.materializeStaticArchiveProductsForRootPackages,
            createDynamicVariantsForLibraryProducts: self.keyed.createDynamicVariantsForLibraryProducts,
            toolchainLibDir: self.keyed.toolchainLibDir,
            pkgConfigDirectories: self.keyed.pkgConfigDirectories,
            supportedSwiftVersions: self.keyed.supportedSwiftVersions,
            pluginScriptRunner: self.pluginScriptRunner,
            pluginCompilationWorkers: pluginCompilationWorkers ?? self.pluginCompilationWorkers,
            disableSandbox: self.keyed.disableSandbox,
            pluginWorkingDirectory: self.keyed.pluginWorkingDirectory,
            additionalFileRules: additionalFileRules ?? self.keyed.additionalFileRules,
            addLocalRpaths: addLocalRpaths ?? self.keyed.addLocalRpaths,
            hostBuildProductsPath: self.keyed.hostBuildProductsPath,
            shouldPreserveSymlinks: self.keyed.shouldPreserveSymlinks,
            hostTriple: self.keyed.hostTriple
        )
    }
}

@Suite
struct PIFCacheTests {
    private func key(_ index: Int) -> PIFCacheKey {
        PIFCacheKey(digest: "key\(index)")
    }

    private func setLastUsed(_ path: AbsolutePath, secondsSince1970: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: secondsSince1970)],
            ofItemAtPath: path.pathString
        )
    }

    @Test
    func storedPIFIsFoundByItsKey() throws {
        try testWithTemporaryDirectory { directory in
            let cache = PIFCache(directory: directory, fileSystem: localFileSystem)
            let path = try cache.store("pif", for: self.key(0))

            #expect(path == directory.appending("manifest-key0.pif"))
            #expect(cache.lookUp(self.key(0)) == path)
            let contents: String = try localFileSystem.readFileContents(path)
            #expect(contents == "pif")
            #expect(cache.lookUp(self.key(1)) == nil)
        }
    }

    @Test
    func leastRecentlyUsedPIFsAreRemoved() throws {
        try testWithTemporaryDirectory { directory in
            let cache = PIFCache(directory: directory, fileSystem: localFileSystem)
            let maximumEntryCount = PIFCache.maximumEntryCount

            // Files that aren't cached PIFs are never removed.
            let unrelatedFiles = ["manifest.pif", "debug.yaml"].map { directory.appending($0) }
            for file in unrelatedFiles {
                try localFileSystem.writeFileContents(file, string: "")
                try self.setLastUsed(file, secondsSince1970: 0)
            }

            // Fill the cache, with the first key used longest ago.
            for index in 0..<maximumEntryCount {
                let path = try cache.store("pif \(index)", for: self.key(index))
                try self.setLastUsed(path, secondsSince1970: 1_000_000 + TimeInterval(index))
            }

            // Using the first key makes the second the least recently used.
            #expect(cache.lookUp(self.key(0)) != nil)
            _ = try cache.store("pif \(maximumEntryCount)", for: self.key(maximumEntryCount))

            #expect(cache.lookUp(self.key(1)) == nil, "the least recently used PIF should be removed")
            for index in [0] + Array(2...maximumEntryCount) {
                #expect(cache.lookUp(self.key(index)) != nil, "PIF \(index) should still be cached")
            }
            for file in unrelatedFiles {
                expectFileExists(at: file)
            }
            let cachedPIFs = try localFileSystem.getDirectoryContents(directory).filter { $0.hasPrefix("manifest-") }
            #expect(cachedPIFs.count == maximumEntryCount)
        }
    }
}
