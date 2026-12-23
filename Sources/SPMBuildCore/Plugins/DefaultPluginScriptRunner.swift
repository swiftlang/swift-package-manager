//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2021-2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(SwiftPMInternal)
public import Basics

public import Foundation
import PackageGraph
public import PackageModel

public import struct TSCBasic.ByteString
import class TSCBasic.FileLock
public import struct Basics.AsyncProcessResult
public import class Basics.AsyncProcess

import struct TSCUtility.SerializedDiagnostics

#if os(Android)
import Android
#endif

/// A plugin script runner that compiles the plugin source files as an executable binary for the host platform, and invokes it as a subprocess.
public struct DefaultPluginScriptRunner: PluginScriptRunner, Cancellable {
    private let fileSystem: FileSystem
    private let cacheDir: Basics.AbsolutePath
    private let toolchain: any Toolchain
    private let extraPluginSwiftCFlags: [String]
    private let enableSandbox: Bool
    private let cancellator: Cancellator
    private let verboseOutput: Bool

    private let sdkRootCache = ThreadSafeBox<Basics.AbsolutePath?>()

    public init(
        fileSystem: Basics.FileSystem,
        cacheDir: Basics.AbsolutePath,
        toolchain: any Toolchain,
        extraPluginSwiftCFlags: [String] = [],
        enableSandbox: Bool = true,
        verboseOutput: Bool = false
    ) {
        self.fileSystem = fileSystem
        self.cacheDir = cacheDir
        self.toolchain = toolchain
        self.extraPluginSwiftCFlags = extraPluginSwiftCFlags
        self.enableSandbox = enableSandbox
        self.cancellator = Cancellator(observabilityScope: .none)
        self.verboseOutput = verboseOutput
    }

    /// Starts evaluating a plugin by compiling it and running it as a subprocess. The name is used as the basename for the executable and auxiliary files.  The tools version controls the availability of APIs in PackagePlugin, and should be set to the tools version of the package that defines the plugin (not the package containing the target to which it is being applied). This function returns immediately and then repeated calls the output handler on the given callback queue as plain-text output is received from the plugin, and then eventually calls the completion handler on the given callback queue once the plugin is done.
    public func runPluginScript(
        sourceFiles: [Basics.AbsolutePath],
        pluginName: String,
        initialMessage: Data,
        toolsVersion: ToolsVersion,
        workingDirectory: Basics.AbsolutePath,
        writableDirectories: [Basics.AbsolutePath],
        readOnlyDirectories: [Basics.AbsolutePath],
        allowNetworkConnections: [SandboxNetworkPermission],
        workers: UInt32,
        fileSystem: FileSystem,
        observabilityScope: ObservabilityScope,
        callbackQueue: DispatchQueue,
        delegate: PluginScriptCompilerDelegate & PluginScriptRunnerDelegate
    ) async throws -> Int32 {
        // If needed, compile the plugin script to an executable. Compilation is skipped if the plugin hasn't changed since it was last compiled.
        let result = try await self.compilePluginScript(
            sourceFiles: sourceFiles,
            pluginName: pluginName,
            toolsVersion: toolsVersion,
            workers: workers,
            observabilityScope: observabilityScope,
            callbackQueue: DispatchQueue.sharedConcurrent,
            delegate: delegate
        )
        guard result.succeeded else {
            // Compilation failed, so throw an error.
            throw DefaultPluginScriptRunnerError.compilationFailed(result)
        }

        // Compilation succeeded, so run the executable.
        return try await self.invoke(
            compiledExec: result.executableFile,
            workingDirectory: workingDirectory,
            writableDirectories: writableDirectories,
            readOnlyDirectories: readOnlyDirectories,
            allowNetworkConnections: allowNetworkConnections,
            initialMessage: initialMessage,
            observabilityScope: observabilityScope,
            callbackQueue: callbackQueue,
            delegate: delegate
        )
    }

    public var hostTriple: Triple {
        return self.toolchain.targetTriple
    }

    public func buildCommandLine(
        sourceFiles: [Basics.AbsolutePath],
        pluginName: String,
        toolsVersion: ToolsVersion,
        workers: UInt32,
        observabilityScope: ObservabilityScope?
    ) -> (commandLine: [String], execName: String, execFilePath: AbsolutePath, diagFilePath: AbsolutePath) {
        // Determine the path of the executable and other produced files.
        let execName = pluginName.spm_mangledToC99ExtendedIdentifier()
        #if os(Windows)
        let execSuffix = ".exe"
        #else
        let execSuffix = ""
        #endif
        let execFilePath = self.cacheDir.appending(component: execName + execSuffix)
        let diagFilePath = self.cacheDir.appending(component: execName + ".dia")
        observabilityScope?.emit(debug: "Compiling plugin to executable at \(execFilePath)")

        // Construct the command line for compiling the plugin script(s).
        // FIXME: Much of this is similar to what the ManifestLoader is doing. This should be consolidated.

        // We use the toolchain's Swift compiler for compiling the plugin.
        var commandLine = [self.toolchain.swiftCompilerPathForManifests.pathString]

        observabilityScope?.emit(debug: "Using compiler \(self.toolchain.swiftCompilerPathForManifests.pathString)")

        // Get access to the path containing the PackagePlugin module and library.
        let pluginLibraryPath = self.toolchain.swiftPMLibrariesLocation.pluginLibraryPath
        let pluginModulesPath = self.toolchain.swiftPMLibrariesLocation.pluginModulesPath

        // if runtimePath is set to "PackageFrameworks" that means we could be developing SwiftPM in Xcode
        // which produces a framework for dynamic package products.
        if pluginLibraryPath.extension == "framework" {
            let parent = pluginLibraryPath.parentDirectory
            commandLine += [
                "-F", parent.pathString,
                "-framework", "PackagePlugin",
                "-Xlinker", "-rpath", "-Xlinker", parent.pathString,
            ]

            // Make sure we can find the swiftmodule
            if parent.basename == "PackageFrameworks" {
                commandLine += ["-I", parent.parentDirectory.pathString]
            } else {
                commandLine += ["-I", parent.pathString]
            }
        } else {
            commandLine += [
                "-L", pluginLibraryPath.pathString,
                "-lPackagePlugin",
            ]
            #if !os(Windows)
            // -rpath argument is not supported on Windows,
            // so we add runtimePath to PATH when executing the manifest instead
            commandLine += ["-Xlinker", "-rpath", "-Xlinker", pluginLibraryPath.pathString]
            #endif
        }

        #if os(macOS)
        // On macOS earlier than 12, add an rpath to the directory that contains the concurrency fallback library.
        if #available(macOS 12.0, *) {
            // Nothing is needed; the system has everything we need.
        }
        else {
            // Add an `-rpath` so the Swift 5.5 fallback libraries can be found.
            let swiftSupportLibPath = self.toolchain.swiftCompilerPathForManifests.parentDirectory.parentDirectory.appending(components: "lib", "swift-5.5", "macosx")
            commandLine += ["-Xlinker", "-rpath", "-Xlinker", swiftSupportLibPath.pathString]
        }
        #endif

        // Use the same minimum deployment target as the PackagePlugin library (with a fallback to the default host triple).
        #if os(macOS)
        if let version = self.toolchain.swiftPMLibrariesLocation.pluginLibraryMinimumDeploymentTarget?.versionString {
            commandLine += ["-target", "\(self.toolchain.targetTriple.tripleString(forPlatformVersion: version))"]
        } else {
            commandLine += ["-target", self.toolchain.targetTriple.tripleString]
        }
        #endif

        // Add any extra flags required as indicated by the ManifestLoader.
        commandLine += self.toolchain.swiftCompilerFlags

        commandLine.append("-g")

        // Add the Swift language version implied by the package tools version.
        commandLine += ["-swift-version", toolsVersion.swiftLanguageVersion.rawValue]

        // Add the PackageDescription version specified by the package tools version, which controls what PackagePlugin API is seen.
        commandLine += ["-package-description-version", toolsVersion.description]

        // if runtimePath is set to "PackageFrameworks" that means we could be developing SwiftPM in Xcode
        // which produces a framework for dynamic package products.
        if pluginModulesPath.extension == "framework" {
            commandLine += ["-I", pluginModulesPath.parentDirectory.parentDirectory.pathString]
        } else {
            commandLine += ["-I", pluginModulesPath.pathString]
        }
        #if os(macOS)
        if let sdkRoot = self.toolchain.sdkRootPath ?? self.sdkRoot() {
            commandLine += ["-sdk", sdkRoot.pathString]
        }
        #endif

        // Honor any module cache override that's set in the environment.
        let moduleCachePath = Environment.current["SWIFTPM_MODULECACHE_OVERRIDE"] ?? Environment.current["SWIFTPM_TESTS_MODULECACHE"]
        if let moduleCachePath {
            commandLine += ["-module-cache-path", moduleCachePath]
        }

        // Parse the plugin as a library so that `@main` is supported even though there might be only a single source file.
        commandLine += ["-parse-as-library"]

        // Enable concurrent compilation.
        commandLine += ["-j\(workers)"]

        // Ask the compiler to create a diagnostics file (we'll put it next to the executable).
        commandLine += ["-Xfrontend", "-serialize-diagnostics-path", "-Xfrontend", diagFilePath.pathString]

        // Add all the source files that comprise the plugin scripts.
        commandLine += sourceFiles.map { $0.pathString }

        // Finally add the output path of the compiled executable.
        commandLine += ["-o", execFilePath.pathString]

        // Add any extra flags passed for the host in the command line
        commandLine += self.extraPluginSwiftCFlags

        if (verboseOutput) {
            commandLine.append("-v")
        }
        return (commandLine, execName, execFilePath, diagFilePath)
    }

    /// Starts compiling a plugin script asynchronously and when done, calls the completion handler on the callback queue with the results (including the path of the compiled plugin executable and with any emitted diagnostics, etc).  Existing compilation results that are still valid are reused, if possible.  This function itself returns immediately after starting the compile.  Note that the completion handler only receives a `.failure` result if the compiler couldn't be invoked at all; a non-zero exit code from the compiler still returns `.success` with a full compilation result that notes the error in the diagnostics (in other words, a `.failure` result only means "failure to invoke the compiler").
    public func compilePluginScript(
        sourceFiles: [Basics.AbsolutePath],
        pluginName: String,
        toolsVersion: ToolsVersion,
        workers: UInt32,
        observabilityScope: ObservabilityScope,
        callbackQueue: DispatchQueue,
        delegate: PluginScriptCompilerDelegate,
        completion userCompletion: @escaping (Result<PluginCompilationResult, Error>) -> Void
    ) {
        let (commandLine, execName, execFilePath, diagFilePath) = self.buildCommandLine(
            sourceFiles: sourceFiles,
            pluginName: pluginName,
            toolsVersion: toolsVersion,
            workers: workers,
            observabilityScope: observabilityScope
        )

        // Pass through the compilation environment.
        let environment = toolchain.swiftCompilerEnvironment

        // First try to create the output directory.
        do {
            observabilityScope.emit(debug: "Plugin compilation output directory '\(execFilePath.parentDirectory)'")
            try FileManager.default.createDirectory(at: execFilePath.parentDirectory.asURL, withIntermediateDirectories: true, attributes: nil)
        }
        catch {
            // Bail out right away if we didn't even get this far.
            return callbackQueue.async {
                userCompletion(.failure(DefaultPluginScriptRunnerError.compilationPreparationFailed(error: error)))
            }
        }

        // Serialize compilation of the same plugin across processes sharing the cache directory, so that
        // concurrent builds don't unlink or overwrite each other's executable. The lock is held until the
        // completion handler is invoked.
        let compilationLock: FileLock
        do {
            let lockFile = execFilePath.parentDirectory.appending(component: execFilePath.basename + ".lock")
            compilationLock = FileLock(at: try TSCAbsolutePath(validating: lockFile.pathString))
            try compilationLock.lock(type: .exclusive, blocking: true)
        } catch {
            return callbackQueue.async {
                userCompletion(.failure(DefaultPluginScriptRunnerError.compilationPreparationFailed(error: error)))
            }
        }
        let completion: (Result<PluginCompilationResult, Error>) -> Void = { result in
            compilationLock.unlock()
            userCompletion(result)
        }

        // Hash the compiler inputs to decide whether we really need to recompile.
        let compilerInputHash: String?
        do {
            // Include the full compiler arguments and environment, and the contents of the source files.
            var stringToHash = commandLine.description
            for (key, value) in toolchain.swiftCompilerEnvironment.sorted(by: { $0.key < $1.key }) {
                stringToHash.append("\(key)=\(value)\n")
            }
            for sourceFile in sourceFiles {
                let source: String = try fileSystem.readFileContents(sourceFile)
                stringToHash.append(source)
            }
            compilerInputHash = ByteString(encodingAsUTF8: stringToHash).sha256Checksum
            observabilityScope.emit(debug: "Computed hash of plugin compilation inputs: \(compilerInputHash!)")
        }
        catch {
            // We couldn't compute the hash. We warn about it but proceed with the compilation (a cache miss).
            observabilityScope.emit(debug: "Couldn't compute hash of plugin compilation inputs", underlyingError: error)
            compilerInputHash = .none
        }

        /// Persisted information about the last time the compiler was invoked.
        struct PersistedCompilationState: Codable {
            var commandLine: [String]
            var environment: Environment
            var inputHash: String?
            var output: String
            var result: Result
            enum Result: Equatable, Codable {
                case exit(code: Int32)
                case abnormal(exception: UInt32)
                case signal(number: Int32)

                init(_ processExitStatus: AsyncProcessResult.ExitStatus) {
                    switch processExitStatus {
                    case .terminated(let code):
                        self = .exit(code: code)
                    #if os(Windows)
                    case .abnormal(let exception):
                        self = .abnormal(exception: exception)
                    #else
                    case .signalled(let signal):
                        self = .signal(number: signal)
                    #endif
                    }
                }
            }

            var succeeded: Bool {
                return result == .exit(code: 0)
            }
        }

        // Check if we already have a compiled executable and a persisted state (we only recompile if things have changed).
        let stateFilePath = self.cacheDir.appending(component: execName + "-state" + ".json")
        var compilationState: PersistedCompilationState? = .none
        if fileSystem.exists(execFilePath) && fileSystem.exists(stateFilePath) {
            do {
                // Try to load the previous compilation state.
                let previousState = try JSONDecoder.makeWithDefaults().decode(
                    path: stateFilePath,
                    fileSystem: fileSystem,
                    as: PersistedCompilationState.self)

                // If it succeeded last time and the compiler inputs are the same, we don't need to recompile.
                if previousState.succeeded && previousState.inputHash == compilerInputHash {
                    compilationState = previousState
                }
            }
            catch {
                // We couldn't read the compilation state file even though it existed. We warn about it but proceed with recompiling.
                observabilityScope.emit(debug: "Couldn't read previous compilation state", underlyingError: error)
            }
        }

        // If we still have a compilation state, it means the executable is still valid and we don't need to do anything.
        if let compilationState {
            // Just call the completion handler with the persisted results.
            let result = PluginCompilationResult(
                succeeded: compilationState.succeeded,
                commandLine: commandLine,
                executableFile: execFilePath,
                diagnosticsFile: diagFilePath,
                compilerOutput: compilationState.output,
                cached: true)
            delegate.skippedCompilingPlugin(cachedResult: result)
            return callbackQueue.async {
                completion(.success(result))
            }
        }

        // Otherwise we need to recompile. We start by telling the delegate.
        delegate.willCompilePlugin(commandLine: commandLine, environment: .init(environment))

        // Clean up any old files to avoid confusion if the compiler can't be invoked.
        do {
            try fileSystem.removeFileTree(execFilePath)
            try fileSystem.removeFileTree(diagFilePath)
            try fileSystem.removeFileTree(stateFilePath)
        }
        catch {
            observabilityScope.emit(debug: "Couldn't clean up before invoking compiler", underlyingError: error)
        }

        // Compile to a temporary sibling path and move it into place on success, so that readers never
        // observe a partially written executable.
        let tempExecFilePath = execFilePath.parentDirectory.appending(component: execFilePath.basename + ".tmp")
        try? fileSystem.removeFileTree(tempExecFilePath)
        var compileCommandLine = commandLine
        if let outputIndex = compileCommandLine.lastIndex(of: "-o"), outputIndex + 1 < compileCommandLine.count {
            compileCommandLine[outputIndex + 1] = tempExecFilePath.pathString
        }

        // Now invoke the compiler asynchronously.
        AsyncProcess.popen(arguments: compileCommandLine, environment: environment, queue: callbackQueue) {
            // We are now on our caller's requested callback queue, so we just call the completion handler directly.
            dispatchPrecondition(condition: .onQueue(callbackQueue))
            completion($0.tryMap { process in
                // Always show compiler output on failure, but only show successful
                // compiler output at verbose log levels.
                let compilerOutput = ((try? process.utf8Output()) ?? "") + ((try? process.utf8stderrOutput()) ?? "")
                if !compilerOutput.isEmpty {
                    observabilityScope.print(
                        compilerOutput,
                        condition: process.exitStatus == .terminated(code: 0)
                            ? .onlyWhenVerbose
                            : .always
                    )
                }

                if process.exitStatus == .terminated(code: 0) {
                    do {
                        try self.fileSystem.move(from: tempExecFilePath, to: execFilePath)
                    } catch {
                        observabilityScope.emit(debug: "Couldn't move compiled plugin into place", underlyingError: error)
                    }
                }
                try? self.fileSystem.removeFileTree(tempExecFilePath)

                // Save the persisted compilation state for possible reuse next time.
                let compilationState = PersistedCompilationState(
                    commandLine: commandLine,
                    environment: toolchain.swiftCompilerEnvironment.cachable,
                    inputHash: compilerInputHash,
                    output: compilerOutput,
                    result: .init(process.exitStatus))
                do {
                    try JSONEncoder.makeWithDefaults().encode(path: stateFilePath, fileSystem: self.fileSystem, compilationState)
                }
                catch {
                    // We couldn't write out the `.state` file. We warn about it but proceed.
                    observabilityScope.emit(debug: "Couldn't save plugin compilation state", underlyingError: error)
                }

                // Construct a PluginCompilationResult for both the successful and unsuccessful cases (to convey diagnostics, etc).
                let result = PluginCompilationResult(
                    succeeded: compilationState.succeeded,
                    commandLine: commandLine,
                    executableFile: execFilePath,
                    diagnosticsFile: diagFilePath,
                    compilerOutput: compilerOutput,
                    cached: false)

                // Tell the delegate that we're done compiling the plugin, passing it the result.
                delegate.didCompilePlugin(result: result)

                // Also return the result to the caller.
                return result
            })
        }
    }

    /// Returns path to the sdk, if possible.
    // FIXME: This is copied from ManifestLoader.  This should be consolidated when ManifestLoader is cleaned up.
    private func sdkRoot() -> Basics.AbsolutePath? {
        return self.sdkRootCache.memoizeOptional(body: {
            var sdkRootPath: Basics.AbsolutePath?
            // Find SDKROOT on macOS using xcrun.
            #if os(macOS)
            let foundPath = try? AsyncProcess.checkNonZeroExit(
                args: "/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"
            )
            guard let sdkRoot = foundPath?.spm_chomp(), !sdkRoot.isEmpty else {
                return nil
            }
            if let path = try? Basics.AbsolutePath(validating: sdkRoot) {
                sdkRootPath = path
            }
            #endif

            return sdkRootPath
        })
    }
    
    /// Private function that invokes a compiled plugin executable and communicates with it until it finishes.
    fileprivate func invoke(
        compiledExec: Basics.AbsolutePath,
        workingDirectory: Basics.AbsolutePath,
        writableDirectories: [Basics.AbsolutePath],
        readOnlyDirectories: [Basics.AbsolutePath],
        allowNetworkConnections: [SandboxNetworkPermission],
        initialMessage: Data,
        observabilityScope: ObservabilityScope,
        callbackQueue: DispatchQueue,
        delegate: PluginScriptRunnerDelegate
    ) async throws -> Int32 {
#if canImport(Darwin) && !os(macOS)
        throw DefaultPluginScriptRunnerError.pluginUnavailable(reason: "subprocess invocations are unavailable on this platform")
#else
        // Construct the command line. Currently we just invoke the executable built from the plugin without any parameters.
        var command = [compiledExec.pathString]

        // Optionally wrap the command in a sandbox, which places some limits on what it can do. In particular, it blocks network access and restricts the paths to which the plugin can make file system changes. It does allow writing to temporary directories.
        if self.enableSandbox {
            command = try Sandbox.apply(
                command: command,
                fileSystem: self.fileSystem,
                strictness: .writableTemporaryDirectory,
                writableDirectories: writableDirectories + [self.cacheDir],
                readOnlyDirectories: readOnlyDirectories,
                allowNetworkConnections: allowNetworkConnections
            )
        }

        // Create and configure a Process. We set the working directory to the cache directory, so that relative paths end up there.
        let process = Foundation.Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())

        var env = Environment.current

        // FIXME: This is largely a workaround for improper rpath setup on Linux. It should be
        // removed once the Swift Build backend switches to use swiftc as the linker driver
        // for targets with Swift sources. For now, limit the scope to non-macOS, so that
        // plugins do not inadvertently use the toolchain stdlib instead of the OS stdlib
        // when built with a Swift.org toolchain.
        #if !os(macOS)
        // Update the environment for any runtime library paths that tools compiled
        // for the command plugin might require after they have been built.
        let runtimeLibPaths = self.toolchain.runtimeLibraryPaths
        for libPath in runtimeLibPaths {
            env.appendPath(key: .libraryPath, value: libPath.pathString)
        }
        #endif

#if os(Windows)
        let pluginLibraryPath = self.toolchain.swiftPMLibrariesLocation.pluginLibraryPath.pathString
        env.prependPath(key: .path, value: pluginLibraryPath)
#endif
        process.environment = .init(env)

        process.currentDirectoryURL = workingDirectory.asURL

        // Set up a pipe for sending structured messages to the plugin on its stdin.
        let stdinPipe = Pipe()
        let outputHandle = stdinPipe.fileHandleForWriting
        let outputQueue = DispatchQueue(label: "plugin-send-queue")
        process.standardInput = stdinPipe

        // Set up a pipe for receiving messages from the plugin on its stdout, bridging each
        // length-delimited message into an async stream that we consume below.
        let stdoutPipe = Pipe()
        let stdoutLock = NSLock()
        let (messages, messagesContinuation) = AsyncStream.makeStream(of: Data.self)
        stdoutPipe.fileHandleForReading.readabilityHandler = { fileHandle in
            // Receive the next message and pass it on to the consumer.
            stdoutLock.withLock {
                do {
                    while let message = try fileHandle.readPluginMessage() {
                        messagesContinuation.yield(message)
                    }
                }
                catch {
                    print("error while trying to read message from plugin: \(error.interpolationDescription)")
                }
                // The reads above block, so getting here means EOF (or an unreadable stream). Stop monitoring:
                // a read source on a closed pipe keeps firing until it is cancelled (on Linux since
                // swift-corelibs-libdispatch#971), which would spin a dispatch worker for the rest of the build.
                fileHandle.readabilityHandler = nil
            }
        }
        process.standardOutput = stdoutPipe

        // Set up a pipe for receiving free-form text output from the plugin on its stderr.
        let stderrPipe = Pipe()
        let stderrLock = NSLock()
        var stderrData = Data()
        let stderrHandler = { (data: Data) in
            // Pass on any available data to the delegate.
            if data.isEmpty { return }
            stderrData.append(contentsOf: data)
            callbackQueue.async { delegate.handleOutput(data: data) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { fileHandle in
            // Read and pass on any available free-form text output from the plugin.
            // We need the lock since we could run concurrently with the termination handler.
            stderrLock.withLock {
                let data = fileHandle.availableData
                // Empty data means EOF; stop monitoring so the read source doesn't keep firing.
                if data.isEmpty {
                    fileHandle.readabilityHandler = nil
                }
                stderrHandler(data)
            }
        }
        process.standardError = stderrPipe

        // Add it to the list of currently running plugin processes, so it can be cancelled if the host is interrupted.
        guard let cancellationKey = self.cancellator.register(process) else {
            throw CancellationError()
        }

        // Drain plugin messages on a task that is not cancelled with the caller. Doing this on the
        // calling task would mean that cancelling the caller ends the `for await` early (an
        // `AsyncStream` iterator is cancellation aware), after which reading
        // `terminationReason`/`terminationStatus` on a process that is still running traps in
        // Foundation. Instead this lives until the termination handler finishes the stream — i.e. until
        // the process has actually exited.
        async let consumer: Void = withUncancelledTask {
            for await message in messages {
                do {
                    if let reply = try await delegate.handleMessage(data: message) {
                        outputQueue.async {
                            do {
                                try outputHandle.writePluginMessage(reply)
                            }
                            catch {
                                print("error while trying to send message to plugin: \(error.interpolationDescription)")
                            }
                        }
                    }
                }
                catch DecodingError.keyNotFound(let key, _) where key.stringValue == "version" {
                    print("message from plugin did not contain a 'version' key, likely an incompatible plugin library is being loaded by the plugin")
                }
                catch {
                    print("error while trying to handle message from plugin: \(error.interpolationDescription)")
                }
            }
        }

        // Run the process and wait for it to terminate. The termination handler reads the exit status —
        // which is only valid once the process has actually terminated — and resumes the continuation, so
        // we never touch `terminationReason`/`terminationStatus` on a running process. This await is not
        // cancellation sensitive: on cancellation we still wait for the cancellator to terminate the
        // process and fire the handler.
        let result: Result<Int32, Error> = await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                // Remove the process from the list of currently running ones.
                self.cancellator.deregister(cancellationKey)

                // Close the output handle through which we talked to the plugin.
                try? outputHandle.close()

                // Read and pass on any remaining free-form text output from the plugin.
                // We need the lock since we could run concurrently with the readability handler.
                stderrLock.withLock {
                    try? stderrPipe.fileHandleForReading.readToEnd().map { stderrHandler($0) }
                }

                // Read and pass on any remaining messages from the plugin.
                let handle = stdoutPipe.fileHandleForReading
                if let handler = handle.readabilityHandler {
                    handler(handle)
                }
                messagesContinuation.finish()

                // Both pipes are drained; make sure neither read source stays armed after the plugin exits.
                handle.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                // Compute a result based on how the process ended. We report an error if it ended with a signal.
                if process.terminationReason == .uncaughtSignal {
                    continuation.resume(returning: .failure(DefaultPluginScriptRunnerError.invocationEndedBySignal(
                        signal: process.terminationStatus,
                        command: command,
                        output: String(decoding: stderrLock.withLock { stderrData }, as: UTF8.self))))
                } else {
                    continuation.resume(returning: .success(process.terminationStatus))
                }
            }

            // Start the plugin process.
            do {
                try process.run()
            }
            catch {
                self.cancellator.deregister(cancellationKey)
                messagesContinuation.finish()
                continuation.resume(returning: .failure(DefaultPluginScriptRunnerError.invocationFailed(error: error, command: command)))
                return
            }

            // Send the initial message to the plugin.
            outputQueue.async {
                try? outputHandle.writePluginMessage(initialMessage)
            }
        }

        // Make sure every message has been handled before returning.
        await consumer

        return try result.get()
#endif
    }

    public func cancel(deadline: DispatchTime) throws {
        try self.cancellator.cancel(deadline: deadline)
    }
}

/// An error encountered by the default plugin runner.
public enum DefaultPluginScriptRunnerError: Error, CustomStringConvertible {
    /// The plugin is not available for some reason.
    case pluginUnavailable(reason: String)

    /// An error occurred while preparing to compile the plugin script.
    case compilationPreparationFailed(error: Error)

    /// An error occurred while compiling the plugin script (e.g. syntax error).
    /// The diagnostics are available in the plugin compilation result.
    case compilationFailed(PluginCompilationResult)

    /// The plugin invocation couldn't be started.
    case invocationFailed(error: Error, command: [String])

    /// The plugin invocation ended by a signal.
    case invocationEndedBySignal(signal: Int32, command: [String], output: String)

    /// The plugin invocation ended with a non-zero exit code.
    case invocationEndedWithNonZeroExitCode(exitCode: Int32, command: [String], output: String)

    /// There was an error communicating with the plugin.
    case pluginCommunicationError(message: String, command: [String], output: String)

    public var description: String {
        func makeContextString(_ command: [String], _ output: String) -> String {
            return "<command: \(command.map{ $0.spm_shellEscaped() }.joined(separator: " "))>, <output:\n\(output.spm_shellEscaped())>"
        }
        switch self {
        case .pluginUnavailable(let reason):
            return "plugin is unavailable: \(reason)"
        case .compilationPreparationFailed(let error):
            return "plugin compilation preparation failed: \(error.interpolationDescription)"
        case .compilationFailed(let result):
            return "plugin compilation failed: \(result)"
        case .invocationFailed(let error, let command):
            return "plugin invocation failed: \(error.interpolationDescription) \(makeContextString(command, ""))"
        case .invocationEndedBySignal(let signal, let command, let output):
            return "plugin process ended by an uncaught signal: \(signal) \(makeContextString(command, output))"
        case .invocationEndedWithNonZeroExitCode(let exitCode, let command, let output):
            return "plugin process ended with a non-zero exit code: \(exitCode) \(makeContextString(command, output))"
        case .pluginCommunicationError(let message, let command, let output):
            return "plugin communication error: \(message) \(makeContextString(command, output))"
        }
    }
}

fileprivate extension FileHandle {
    
    func writePluginMessage(_ message: Data) throws {
        // Write the header (a 64-bit length field in little endian byte order).
        var length = UInt64(littleEndian: UInt64(message.count))
        let header = Swift.withUnsafeBytes(of: &length) { Data($0) }
        assert(header.count == 8)
        try self.write(contentsOf: header)
        
        // Write the payload.
        try self.write(contentsOf: message)
    }
    
    func readPluginMessage() throws -> Data? {
        // Read the header (a 64-bit length field in little endian byte order).
        guard let header = try self.read(upToCount: 8) else { return nil }
        guard header.count == 8 else {
            throw PluginMessageError.truncatedHeader
        }
        let length = header.withUnsafeBytes{ $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard length >= 2 else {
            throw PluginMessageError.invalidPayloadSize
        }

        // Read and return the message.
        guard let message = try self.read(upToCount: Int(length)), message.count == length else {
            throw PluginMessageError.truncatedPayload
        }
        return message
    }

    enum PluginMessageError: Swift.Error {
        case truncatedHeader
        case invalidPayloadSize
        case truncatedPayload
    }
}
