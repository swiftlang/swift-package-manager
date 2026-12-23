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

@_spi(SwiftPMInternal)
import Basics

@_spi(SwiftPMInternal)
import PackageModel

@testable import SPMBuildCore
import _InternalTestSupport
import Testing

struct PluginCompilationConcurrencyTests {
    private final class Delegate: PluginScriptCompilerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _compiled = 0
        private var _skipped = 0
        var compiled: Int { lock.withLock { _compiled } }
        var skipped: Int { lock.withLock { _skipped } }
        func willCompilePlugin(commandLine: [String], environment: [String: String]) {}
        func didCompilePlugin(result: PluginCompilationResult) { lock.withLock { _compiled += 1 } }
        func skippedCompilingPlugin(cachedResult: PluginCompilationResult) { lock.withLock { _skipped += 1 } }
    }

    /// Concurrent compilations of the same plugin sharing a cache directory must be serialized, so exactly one
    /// of them compiles and the rest reuse its result, and the executable is never observed missing.
    @Test(.requireHostOS(.macOS))
    func concurrentCompilationsShareOneExecutable() async throws {
        try await withTemporaryDirectory(removeTreeOnDeinit: true) { tmpPath in
            let source = tmpPath.appending("plugin.swift")
            try localFileSystem.writeFileContents(source, string: """
                import PackagePlugin
                @main struct MyBuildToolPlugin: BuildToolPlugin {
                    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] { [] }
                }
                """)

            let runner = DefaultPluginScriptRunner(
                fileSystem: localFileSystem,
                cacheDir: tmpPath.appending("plugin-cache"),
                toolchain: try UserToolchain.default
            )
            let delegate = Delegate()
            let observability = ObservabilitySystem.makeForTesting()

            let results = try await withThrowingTaskGroup(of: PluginCompilationResult.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        try await runner.compilePluginScript(
                            sourceFiles: [source],
                            pluginName: "MyPlugin",
                            toolsVersion: .current,
                            workers: 1,
                            observabilityScope: observability.topScope,
                            callbackQueue: DispatchQueue.sharedConcurrent,
                            delegate: delegate
                        )
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }

            let allSucceeded = results.allSatisfy { $0.succeeded }
            #expect(allSucceeded, "\(results.map { $0.compilerOutput })")
            #expect(delegate.compiled == 1)
            #expect(delegate.skipped == 3)
            for result in results {
                #expect(localFileSystem.exists(result.executableFile))
            }
        }.value
    }
}
