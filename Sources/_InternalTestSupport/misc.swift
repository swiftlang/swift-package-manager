//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2020 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Foundation
public import Basics
public import struct Foundation.URL
#if os(macOS)
public import class Foundation.Bundle
#endif
import OrderedCollections
#if canImport(System)
public import System
#else
public import SystemPackage
#endif

@_spi(DontAdoptOutsideOfSwiftPMExposedForBenchmarksAndTestsOnly)
import PackageGraph

import PackageLoading
public import PackageModel
import SourceControl
public import SPMBuildCore
public import struct SPMBuildCore.BuildParameters
import TSCTestSupport
public import Workspace
package import enum Commands.CoverageFormat
public import Testing
import func XCTest.XCTFail
import struct XCTest.XCTSkip

public import class TSCBasic.Process
public import struct TSCBasic.ByteString

import enum TSCUtility.Git

@_spi(SwiftPMCoreCommandsTestSupport) import CoreCommands

@_exported import enum TSCTestSupport.StringPattern

@available(*, deprecated, message: "Use CiEnvironment.runningInSmokeTestPipeline")
public let isInCiEnvironment = CiEnvironment.runningInSmokeTestPipeline

@available(*, deprecated, message: "Use CiEnvironment.isSelfHostedCiEnvironment")
public let isSelfHostedCiEnvironment = CiEnvironment.runningInSelfHostedPipeline

public struct CiEnvironmentStruct {
    public let runningInSmokeTestPipeline = ProcessInfo.processInfo.environment["SWIFTCI_USE_LOCAL_DEPS"] != nil
    public let runningInSelfHostedPipeline = ProcessInfo.processInfo.environment["SWIFTCI_IS_SELF_HOSTED"] != nil
}

public let CiEnvironment = CiEnvironmentStruct()

public let isRealSigningIdentyEcLabelEnvVarSet =
    ProcessInfo.processInfo.environment["REAL_SIGNING_IDENTITY_EC_LABEL"] != nil

public let isRealSigningIdentitTestDefined = {
    #if ENABLE_REAL_SIGNING_IDENTITY_TEST
        return true
    #else
        return false
    #endif
}()

public let duplicateSymbolRegex: Regex<AnyRegexOutput>? = {
    do {
        return try Regex(".*One of the duplicates must be removed or renamed.")
    } catch {
        return nil
    }
}()

/// Wrapper function for tests that need task-local working directory isolation.
/// This prevents process pollution in parallel tests by using @TaskLocal instead of ProcessEnv.chdir().
///
/// - Parameters:
///   - path: The working directory to set for the duration of the operation
///   - operation: The closure to execute with the task-local working directory
/// - Returns: The result of the operation
public func withTaskLocalWorkingDirectory<T>(
    _ path: AbsolutePath,
    operation: () async throws -> T
) async rethrows -> T {
    return try await SwiftCommandState.TestContext.$currentWorkingDirectory.withValue(path, operation: operation)
}

/// Test helper utility for executing a block with a temporary directory.
public func testWithTemporaryDirectory(
    function: StaticString = #function,
    body: (AbsolutePath) throws -> Void
) throws {
    let body2 = { (path: TSCAbsolutePath) in
        try body(AbsolutePath(path))
    }

    try TSCTestSupport.testWithTemporaryDirectory(
        function: function,
        body: body2
    )
}

@discardableResult
public func testWithTemporaryDirectory<Result>(
    function: StaticString = #function,
    body: (AbsolutePath) async throws -> Result
) async throws -> Result {
    let cleanedFunction = function.description
        .replacing("(", with: "")
        .replacing(")", with: "")
        .replacing(".", with: "")
        .replacing(":", with: "_")
    return try await withTemporaryDirectory(prefix: "spm-tests-\(cleanedFunction)") { tmpDirPath in
        defer {
            // Unblock and remove the tmp dir on deinit.
            try? localFileSystem.chmod(.userWritable, path: tmpDirPath, options: [.recursive])
            try? localFileSystem.removeFileTree(tmpDirPath)
        }
        return try await body(tmpDirPath)
    }
}

/// Test-helper function that runs a block of code on a copy of a test fixture
/// package.  The copy is made into a temporary directory, and the block is
/// given a path to that directory.  The block is permitted to modify the copy.
/// The temporary copy is deleted after the block returns.  The fixture name may
/// contain `/` characters, which are treated as path separators, exactly as if
/// the name were a relative path.
@available(*, deprecated, message: "Migrate test to Swift Testing and use 'fixture' instead")
@discardableResult public func fixtureXCTest<T>(
    name: String,
    createGitRepo: Bool = false,
    file: StaticString = #file,
    line: UInt = #line,
    body: (AbsolutePath) throws -> T
) throws -> T {
    do {
        // Make a suitable test directory name from the fixture subpath.
        let fixtureSubpath = try RelativePath(validating: name)
        let copyName = fixtureSubpath.components.joined(separator: "_")

        // Create a temporary directory for the duration of the block.
        return try withTemporaryDirectory(prefix: copyName) { tmpDirPath in

            defer {
                // Unblock and remove the tmp dir on deinit.
                try? localFileSystem.chmod(.userWritable, path: tmpDirPath, options: [.recursive])
                try? localFileSystem.removeFileTree(tmpDirPath)
            }

            let fixtureDir = try verifyFixtureExists(at: fixtureSubpath, file: file, line: line)
            let preparedFixture = try setup(
                fixtureDir: fixtureDir,
                in: tmpDirPath,
                copyName: copyName,
                createGitRepo:createGitRepo
            )
            return try body(preparedFixture)
        }
    } catch SwiftPMError.executionFailure(let error, let output, let stderr) {
        print("**** FAILURE EXECUTING SUBPROCESS ****")
        print("output:", output)
        print("stderr:", stderr)
        throw error
    }
}

@discardableResult public func fixture<T>(
    name: String,
    createGitRepo: Bool = false,
    removeFixturePathOnDeinit: Bool = true,
    file: StaticString = #file,
    line: UInt = #line,
    sourceLocation: SourceLocation = #_sourceLocation,
    body: (AbsolutePath) throws -> T
) throws -> T {
    do {
        // Make a suitable test directory name from the fixture subpath.
        let fixtureSubpath = try RelativePath(validating: name)
        let copyName = fixtureSubpath.components.joined(separator: "_")

        // Create a temporary directory for the duration of the block.
        return try withTemporaryDirectory(
            prefix: copyName,
            removeTreeOnDeinit: removeFixturePathOnDeinit,
        ) { tmpDirPath in

            defer {
                if removeFixturePathOnDeinit {
                    // Unblock and remove the tmp dir on deinit.
                    try? localFileSystem.chmod(.userWritable, path: tmpDirPath, options: [.recursive])
                    try? localFileSystem.removeFileTree(tmpDirPath)
                }
            }

            let fixtureDir = try verifyFixtureExists(at: fixtureSubpath, sourceLocation: sourceLocation)
            let preparedFixture = try setup(
                fixtureDir: fixtureDir,
                in: tmpDirPath,
                copyName: copyName,
                createGitRepo:createGitRepo
            )
            return try body(preparedFixture)
        }
    } catch SwiftPMError.executionFailure(let error, let output, let stderr) {
        print("**** FAILURE EXECUTING SUBPROCESS ****")
        print("output:", output)
        print("stderr:", stderr)
        throw error
    }
}

public enum TestError: Error {
    case platformNotSupported
}

/// Copies `source` to `destination` such that `destination` never becomes visible in a
/// partially-written or under-permissioned state: the file is written to a temporary path in
/// `destination`'s parent directory, given `source`'s executable permission, then atomically
/// moved into place.
public func copyFileAtomically(
    from source: AbsolutePath,
    to destination: AbsolutePath,
    fileSystem: FileSystem = localFileSystem,
) throws {
    let bytes = try fileSystem.readFileContents(source)
    let temporaryDestination = destination.parentDirectory.appending(
        component: ".\(destination.basename).copying-\(UUID().uuidString)"
    )
    let isExecutable = fileSystem.isExecutableFile(source)
    do {
        if type(of: fileSystem) == type(of: localFileSystem) {
            try writeNewFileCloseOnExec(bytes, to: temporaryDestination, executable: isExecutable)
        } else {
            try fileSystem.writeFileContents(temporaryDestination, bytes: bytes)
            if isExecutable {
                try fileSystem.chmod(.executable, path: temporaryDestination, options: [])
            }
        }
        try fileSystem.move(from: temporaryDestination, to: destination)
    } catch {
        try? fileSystem.removeFileTree(temporaryDestination)
        throw error
    }
}

/// Writes `contents` to a new file at `path` and marks it executable, for scripts that a test runs right after writing them. The file is written through `writeNewFileCloseOnExec`, so a process spawned concurrently does not inherit a write handle to it, which would make running it fail with `ETXTBSY`.
public func writeExecutableFile(_ contents: String, to path: AbsolutePath) throws {
    try writeNewFileCloseOnExec(ByteString(encodingAsUTF8: contents), to: path, executable: true)
}

/// Creates `path` (failing if it already exists), writes all of `bytes` to it, and closes it.
///
/// The descriptor is close-on-exec, so a process spawned from another thread while the file is open does not inherit a write handle to it. An inherited write handle makes a later `exec` of the file fail with `ETXTBSY`.
///
/// With `executable`, the file is created with execute permission, subject to the umask. On Windows the mode is translated into an ACL, and running a file requires the execute right.
///
/// `afterWriting` runs with the descriptor while it is still open.
public func writeNewFileCloseOnExec(
    _ bytes: ByteString,
    to path: AbsolutePath,
    executable: Bool = false,
    afterWriting: ((FileDescriptor) throws -> Void)? = nil
) throws {
    let permissions: FilePermissions =
        executable
        ? [.ownerReadWriteExecute, .groupReadWriteExecute, .otherReadWriteExecute]
        : [.ownerReadWrite, .groupReadWrite, .otherReadWrite]
    let file = try FileDescriptor.open(
        FilePath(path.pathString),
        .writeOnly,
        options: [.create, .exclusiveCreate, .closeOnExec],
        permissions: permissions
    )
    do {
        try file.writeAll(bytes.contents)
        try afterWriting?(file)
        try file.close()
    } catch {
        try? file.close()
        try? localFileSystem.removeFileTree(path)
        throw error
    }
}

@available(*, deprecated, message: "Migrate test to Swift Testing and use 'fixture' instead")
@discardableResult public func fixtureXCTest<T>(
    name: String,
    createGitRepo: Bool = false,
    file: StaticString = #file,
    line: UInt = #line,
    body: (AbsolutePath) async throws -> T
) async throws -> T {
    do {
        // Make a suitable test directory name from the fixture subpath.
        let fixtureSubpath = try RelativePath(validating: name)
        let copyName = fixtureSubpath.components.joined(separator: "_")

        // Create a temporary directory for the duration of the block.
        return try await withTemporaryDirectory(prefix: copyName) { tmpDirPath in

            defer {
                // Unblock and remove the tmp dir on deinit.
                try? localFileSystem.chmod(.userWritable, path: tmpDirPath, options: [.recursive])
                try? localFileSystem.removeFileTree(tmpDirPath)
            }

            let fixtureDir = try verifyFixtureExists(at: fixtureSubpath, file: file, line: line)
            let preparedFixture = try setup(
                fixtureDir: fixtureDir,
                in: tmpDirPath,
                copyName: copyName,
                createGitRepo:createGitRepo
            )
            return try await body(preparedFixture)
        }
    } catch SwiftPMError.executionFailure(let error, let output, let stderr) {
        print("**** FAILURE EXECUTING SUBPROCESS ****")
        print("output:", output)
        print("stderr:", stderr)
        throw error
    }
}

@discardableResult public func fixture<T>(
    name: String,
    createGitRepo: Bool = false,
    removeFixturePathOnDeinit: Bool = true,
    file: StaticString = #file,
    line: UInt = #line,
    sourceLocation: SourceLocation = #_sourceLocation,
    body: (AbsolutePath) async throws -> T
) async throws -> T {
    do {
        // Make a suitable test directory name from the fixture subpath.
        let fixtureSubpath = try RelativePath(validating: name)
        let copyName = fixtureSubpath.components.last!

        // Create a temporary directory for the duration of the block.
        return try await withTemporaryDirectory(
            prefix: copyName,
            removeTreeOnDeinit: removeFixturePathOnDeinit
        ) { tmpDirPath in

            defer {
                if removeFixturePathOnDeinit {
                    // Unblock and remove the tmp dir on deinit.
                    try? localFileSystem.chmod(.userWritable, path: tmpDirPath, options: [.recursive])
                    try? localFileSystem.removeFileTree(tmpDirPath)
                }
            }

            let fixtureDir = try verifyFixtureExists(at: fixtureSubpath, file: file, line: line, sourceLocation: sourceLocation)
            let preparedFixture = try setup(
                fixtureDir: fixtureDir,
                in: tmpDirPath,
                copyName: copyName,
                createGitRepo:createGitRepo
            )
            return try await body(preparedFixture)
        }
    } catch SwiftPMError.executionFailure(let error, let output, let stderr) {
        print("**** FAILURE EXECUTING SUBPROCESS ****")
        print("output:", output)
        print("stderr:", stderr)
        throw error
    }
}

package let fixturesDirectory: AbsolutePath = {
    guard let resourceURL = Bundle.module.resourceURL else {
        fatalError("Unable to locate the _InternalTestSupport resource bundle")
    }
    return try! AbsolutePath(validating: resourceURL.appendingPathComponent("Fixtures").path)
}()

fileprivate func verifyFixtureExists(
    at fixtureSubpath: RelativePath,
    file: StaticString = #file,
    line: UInt = #line,
    sourceLocation: SourceLocation = #_sourceLocation,
) throws -> AbsolutePath {
    let fixtureDir = fixturesDirectory.appending(fixtureSubpath)

    // Check that the fixture is really there.
    guard localFileSystem.isDirectory(fixtureDir) else {
        if Test.current != nil {
            Issue.record(
                "No such fixture: \(fixtureDir)",
                sourceLocation: sourceLocation,
            )
        } else {
            XCTFail("No such fixture: \(fixtureDir)", file: file, line: line)
        }
        throw SwiftPMError.packagePathNotFound
    }

    return fixtureDir
}

fileprivate func setup(
    fixtureDir: AbsolutePath,
    in tmpDirPath: AbsolutePath,
    copyName: String,
    createGitRepo: Bool,
) throws -> AbsolutePath {
    func copy(from srcDir: AbsolutePath, to dstDir: AbsolutePath) throws {

        // Pure Swift copy implementation that follows symlinks
        func copyItem(from source: AbsolutePath, to destination: AbsolutePath) throws {
            // Resolve symlinks to follow them
            let resolvedSource: AbsolutePath
            if localFileSystem.isSymlink(source) {
                resolvedSource = try resolveSymlinks(source)
            } else {
                resolvedSource = source
            }

            if localFileSystem.isDirectory(resolvedSource) {
                // Create destination directory if it doesn't exist
                if !localFileSystem.exists(destination) {
                    try localFileSystem.createDirectory(destination, recursive: true)
                }

                // Recursively copy directory contents
                let contents = try localFileSystem.getDirectoryContents(resolvedSource)
                for item in contents {
                    let sourcePath = resolvedSource.appending(component: item)
                    let destPath = destination.appending(component: item)
                    try copyItem(from: sourcePath, to: destPath)
                }
            } else if localFileSystem.isFile(resolvedSource) {
                try copyFileAtomically(from: resolvedSource, to: destination)
            }
        }

        try copyItem(from: srcDir, to: dstDir)
        // Ensure we get a clean test fixture.
        try localFileSystem.removeFileTree(dstDir.appending(component: ".build"))
        try localFileSystem.removeFileTree(dstDir.appending(component: ".swiftpm"))
    }

    // The fixture contains either a checkout or just a Git directory.
    if localFileSystem.isFile(fixtureDir.appending("Package.swift")) {
        // It's a single package, so copy the whole directory as-is.
        let dstDir = tmpDirPath.appending(component: copyName)
        try copy(from: fixtureDir, to: dstDir)
        // Invoke the block, passing it the path of the copied fixture.
        return dstDir
    }
    // Copy each of the package directories and construct a git repo in it.
    for fileName in try localFileSystem.getDirectoryContents(fixtureDir).sorted() {
        let srcDir = fixtureDir.appending(component: fileName)
        guard localFileSystem.isDirectory(srcDir) else { continue }
        let dstDir = tmpDirPath.appending(component: fileName)

        try copy(from: srcDir, to: dstDir)
        if createGitRepo {
            initGitRepo(dstDir, tag: "1.2.3", addFile: false)
        }
    }
    return tmpDirPath
}

/// Test-helper function that creates a new Git repository in a directory.  The new repository will contain
/// exactly one empty file unless `addFile` is `false`, and if a tag name is provided, a tag with that name will be
/// created.
public func initGitRepo(
    _ dir: AbsolutePath,
    tag: String? = nil,
    addFile: Bool = true,
    file: StaticString = #file,
    line: UInt = #line
) {
    initGitRepo(dir, tags: tag.flatMap { [$0] } ?? [], addFile: addFile, file: file, line: line)
}

public func initGitRepo(
    _ dir: AbsolutePath,
    tags: [String],
    addFile: Bool = true,
    file: StaticString = #file,
    line: UInt = #line,
    sourceLocation: SourceLocation = #_sourceLocation,
) {
    do {
        // Create .git directory structure
        let gitDir = dir.appending(".git")
        try localFileSystem.createDirectory(gitDir, recursive: false)
        try localFileSystem.createDirectory(gitDir.appending("objects"), recursive: false)
        try localFileSystem.createDirectory(gitDir.appending("refs").appending("heads"), recursive: true)
        try localFileSystem.createDirectory(gitDir.appending("refs").appending("tags"), recursive: true)

        // Write minimal config file
        let configContent = """
            [core]
            \trepositoryformatversion = 0
            \tfilemode = true
            \tbare = false
            [user]
            \temail = example@example.com
            \tname = Example Example
            [commit]
            \tgpgsign = false
            """
        try localFileSystem.writeFileContents(gitDir.appending("config"), string: configContent)

        // Create initial file if requested
        if addFile {
            let file = dir.appending("file.swift")
            try localFileSystem.writeFileContents(file, bytes: "")
        }

        // Use git to create initial commit (still need this for proper object creation)
        // But we've eliminated config commands and init overhead
        let repo = GitRepository(path: dir)

        // Write HEAD to point to main branch
        try localFileSystem.writeFileContents(gitDir.appending("HEAD"), string: "ref: refs/heads/main\n")

        // Stage and commit
        try repo.stageEverything()
        try repo.commit(message: "msg")

        // Create tags directly by writing ref files
        let commitHash = try repo.getCurrentRevision().identifier
        for tag in tags {
            try localFileSystem.writeFileContents(
                gitDir.appending("refs").appending("tags").appending(tag),
                string: "\(commitHash)\n"
            )
        }
    } catch {
        if Test.current != nil {
            Issue.record(
                "\(error.interpolationDescription)",
                sourceLocation: sourceLocation,
            )
        } else {
            XCTFail("\(error.interpolationDescription)", file: file, line: line)
        }
    }
}

public func getBuildSystemArgs(for buildSystem: BuildSystemProvider.Kind?) -> [String] {
    guard let system = buildSystem else { return [] }

    return [
        "--build-system",
        "\(system)"
    ]
}

@discardableResult
public func executeSwiftBuild(
    _ packagePath: AbsolutePath?,
    configuration: BuildConfiguration = .debug,
    extraArgs: [String] = [],
    Xcc: [String] = [],
    Xld: [String] = [],
    Xswiftc: [String] = [],
    env: Environment? = nil,
    buildSystem: BuildSystemProvider.Kind,
    throwIfCommandFails: Bool = true,
) async throws -> (stdout: String, stderr: String) {
    let args = swiftArgs(
        configuration: configuration,
        extraArgs: extraArgs,
        Xcc: Xcc,
        Xld: Xld,
        Xswiftc: Xswiftc,
        buildSystem: buildSystem
    )
    return try await SwiftPM.Build.execute(args, packagePath: packagePath, env: env, throwIfCommandFails: throwIfCommandFails)
}

public func getBinPath(
    _ packagePath: AbsolutePath?,
    configuration: BuildConfiguration = .debug,
    extraArgs: [String] = [],
    Xcc: [String] = [],
    Xld: [String] = [],
    Xswiftc: [String] = [],
    env: Environment? = nil,
    buildSystem: BuildSystemProvider.Kind,
) async throws -> AbsolutePath {
    let output = try await executeSwiftBuild(
        packagePath,
        configuration: configuration,
        extraArgs: extraArgs + ["--show-bin-path"],
        Xcc: Xcc,
        Xld: Xld,
        Xswiftc: Xswiftc,
        env: env,
        buildSystem: buildSystem,
    )
    return try AbsolutePath(validating: output.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
}

@discardableResult
public func executeSwiftRun(
    _ packagePath: AbsolutePath?,
    _ executable: String?,
    configuration: BuildConfiguration = .debug,
    extraArgs: [String] = [],
    Xcc: [String] = [],
    Xld: [String] = [],
    Xswiftc: [String] = [],
    env: Environment? = nil,
    buildSystem: BuildSystemProvider.Kind,
) async throws -> (stdout: String, stderr: String) {
    var args = swiftArgs(
        configuration: configuration,
        extraArgs: extraArgs,
        Xcc: Xcc,
        Xld: Xld,
        Xswiftc: Xswiftc,
        buildSystem: buildSystem
    )
    if let executable {
        args.append(executable)
    }
    return try await SwiftPM.Run.execute(args, packagePath: packagePath, env: env)
}

@discardableResult
public func executeSwiftPackage(
    _ packagePath: AbsolutePath?,
    configuration: BuildConfiguration = .debug,
    extraArgs: [String] = [],
    Xcc: [String] = [],
    Xld: [String] = [],
    Xswiftc: [String] = [],
    env: Environment? = nil,
    buildSystem: BuildSystemProvider.Kind,
) async throws -> (stdout: String, stderr: String) {
    let args = swiftArgs(
        configuration: configuration,
        extraArgs: extraArgs,
        Xcc: Xcc,
        Xld: Xld,
        Xswiftc: Xswiftc,
        buildSystem: buildSystem
    )
    return try await SwiftPM.Package.execute(args, packagePath: packagePath, env: env)
}

@discardableResult
public func executeSwiftPackageRegistry(
    _ packagePath: AbsolutePath?,
    configuration: BuildConfiguration = .debug,
    extraArgs: [String] = [],
    Xcc: [String] = [],
    Xld: [String] = [],
    Xswiftc: [String] = [],
    env: Environment? = nil,
    buildSystem: BuildSystemProvider.Kind,
) async throws -> (stdout: String, stderr: String) {
    let args = swiftArgs(
        configuration: configuration,
        extraArgs: extraArgs,
        Xcc: Xcc,
        Xld: Xld,
        Xswiftc: Xswiftc,
        buildSystem: buildSystem
    )
    return try await SwiftPM.Registry.execute(args, packagePath: packagePath, env: env)
}

@discardableResult
public func executeSwiftTest(
    _ packagePath: AbsolutePath?,
    configuration: BuildConfiguration = .debug,
    extraArgs: [String] = [],
    Xcc: [String] = [],
    Xld: [String] = [],
    Xswiftc: [String] = [],
    Xcov: [String] = [],
    env: Environment? = nil,
    buildSystem: BuildSystemProvider.Kind,
    throwIfCommandFails: Bool = false,
) async throws -> (stdout: String, stderr: String) {
    let args = swiftArgs(
        configuration: configuration,
        extraArgs: extraArgs,
        Xcc: Xcc,
        Xld: Xld,
        Xswiftc: Xswiftc,
        Xcov: Xcov,
        buildSystem: buildSystem
    )
    return try await SwiftPM.Test.execute(args, packagePath: packagePath, env: env, throwIfCommandFails: throwIfCommandFails)
}

private func swiftArgs(
    configuration: BuildConfiguration,
    extraArgs: [String],
    Xcc: [String],
    Xld: [String],
    Xswiftc: [String],
    Xcov: [String] = [],
    buildSystem: BuildSystemProvider.Kind?
) -> [String] {
    var args = configuration.buildArgs
    args += Xcc.flatMap { ["-Xcc", $0] }
    args += Xld.flatMap { ["-Xlinker", $0] }
    args += Xswiftc.flatMap { ["-Xswiftc", $0] }
    args += getBuildSystemArgs(for: buildSystem)
    args += Xcov.flatMap { ["-Xcov", $0] }
    args += extraArgs
    return args
}

extension BuildConfiguration {
    public var buildArgs: [String] {
        var args = ["--configuration"]
        switch self {
        case .debug:
            args.append("debug")
        case .release:
            args.append("release")
        }
        return args
    }
}


public let emptyZipFile = ByteString([0x80, 0x75, 0x05, 0x06] + [UInt8](repeating: 0x00, count: 18))

extension FileSystem {
    @_disfavoredOverload
    public func createEmptyFiles(at root: AbsolutePath, files: String...) {
        self.createEmptyFiles(at: TSCAbsolutePath(root), files: files)
    }

    @_disfavoredOverload
    public func createEmptyFiles(at root: AbsolutePath, files: [String]) {
        self.createEmptyFiles(at: TSCAbsolutePath(root), files: files)
    }
}

extension URL {
    public init(_ value: StringLiteralType) {
        self.init(string: value)!
    }
}

extension URL {
    public init(stringLiteral value: String) {
        self.init(string: value)!
    }
}

extension PackageIdentity {
    public init(stringLiteral value: String) {
        self = Self.plain(value)
    }
}

extension PackageIdentity {
    public static func registry(_ value: String) -> RegistryIdentity {
        Self.plain(value).registry!
    }
}

extension AbsolutePath {
    public init(_ value: StringLiteralType) {
        try! self.init(validating: value)
    }
}

extension AbsolutePath {
    public init(stringLiteral value: String) {
        try! self.init(validating: value)
    }
}

extension AbsolutePath {
    public init(_ path: StringLiteralType, relativeTo basePath: AbsolutePath) {
        try! self.init(validating: path, relativeTo: basePath)
    }
}

extension RelativePath {
    @available(*, deprecated, message: "use direct string instead")
    public init(static path: StaticString) {
        let pathString = path.withUTF8Buffer {
            String(decoding: $0, as: UTF8.self)
        }
        try! self.init(validating: pathString)
    }
}

extension RelativePath {
    public init(_ value: StringLiteralType) {
        try! self.init(validating: value)
    }
}

extension RelativePath {
    public init(stringLiteral value: String) {
        try! self.init(validating: value)
    }
}

extension InitPackage {
    public convenience init(
        name: String,
        packageType: PackageType,
        supportedTestingLibraries: Set<TestingLibrary> = [.swiftTesting],
        destinationPath: AbsolutePath,
        fileSystem: FileSystem,
        swiftLanguageModes: [SwiftLanguageVersion] = []
    ) throws {
        try self.init(
            name: name,
            options: InitPackageOptions(packageType: packageType, supportedTestingLibraries: supportedTestingLibraries, swiftLanguageModes: swiftLanguageModes),
            destinationPath: destinationPath,
            installedSwiftPMConfiguration: .default,
            fileSystem: fileSystem
        )
    }
}

extension RelativePath: ExpressibleByStringLiteral {}
extension RelativePath: ExpressibleByStringInterpolation {}
extension URL: @retroactive ExpressibleByStringLiteral {}
extension URL: @retroactive ExpressibleByStringInterpolation {}
extension PackageIdentity: ExpressibleByStringLiteral {}
extension PackageIdentity: ExpressibleByStringInterpolation {}
extension AbsolutePath: ExpressibleByStringLiteral {}
extension AbsolutePath: ExpressibleByStringInterpolation {}

public func getNumberOfMatches(of match: String, in value: String) -> Int {
    guard match.count != 0 else { return 0 }
    return value.ranges(of: match).count
}

public extension String {
    var withSwiftLineEnding: String {
        return replacingOccurrences(of: "\r\n", with: "\n")
    }
}

public func executableName(_ name: String) -> String {
#if os(Windows)
  if name.count > 4, name.suffix(from: name.index(name.endIndex, offsetBy: -4)) == ProcessInfo.exeSuffix {
    return name
  }
  return "\(name)\(ProcessInfo.exeSuffix)"
#else
  return name
#endif
}

package func getCoveragePath(
    _ path: AbsolutePath,
    with buildData: BuildData,
    format: CoverageFormat? = nil,
) async throws -> String {
    let additionalArgs: [String] = if let format {
        ["--coverage-format", format.rawValue]
    } else {
        []
    }
    return try await executeSwiftTest(
            path,
            configuration: buildData.config,
            extraArgs: [
                "--show-coverage-path",
            ] + additionalArgs,
            buildSystem: buildData.buildSystem,
            throwIfCommandFails: true,
        ).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
