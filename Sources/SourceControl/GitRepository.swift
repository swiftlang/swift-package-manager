//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(ProcessEnvironmentBlockShim)
public import Basics
public import Dispatch
import class Foundation.NSLock
import class Foundation.Process
import class Foundation.ProcessInfo
import struct Foundation.URL

import struct PackageModel.CanonicalPackageURL

public import struct TSCBasic.ByteString
public import protocol TSCBasic.DiagnosticLocation
public import struct TSCBasic.FileInfo
public import enum TSCBasic.FileMode
public import struct TSCBasic.FileSystemError
public import class Basics.AsyncProcess
public import struct Basics.AsyncProcessResult
public import struct TSCBasic.RegEx

public import protocol TSCUtility.DiagnosticLocationProviding
public import enum TSCUtility.Git

// MARK: - GitShellHelper

/// Helper for shelling out to `git`
private struct GitShellHelper {
    private let cancellator: Cancellator
    private let cachedIsGitLFSInstalled = ThreadSafeBox<Bool?>()

    init(cancellator: Cancellator) {
        self.cancellator = cancellator
    }

    /// Private function to invoke the Git tool with its default environment and given set of arguments.  The specified
    /// failure message is used only in case of error.  This function waits for the invocation to finish and returns the
    /// output as a string.
    func run(
        _ args: [String],
        environment: Environment = .init(Git.environmentBlock),
        outputRedirection: AsyncProcess.OutputRedirection = .collect
    ) throws -> String {
        let arguments = gitNetworkTimeoutOverrides(environment: environment) + args
        let process = AsyncProcess(
            arguments: [Git.tool] + arguments,
            environment: environment,
            outputRedirection: outputRedirection
        )
        do {
            guard let terminationKey = self.cancellator.register(process) else {
                throw CancellationError() // terminating
            }
            defer { self.cancellator.deregister(terminationKey) }
            try process.launch()
            let result = try process.waitUntilExit()
            guard result.exitStatus == .terminated(code: 0) else {
                throw GitShellError(result: result)
            }
            return try result.utf8Output().spm_chomp()
        } catch let error as CancellationError {
            throw error
        } catch let error as GitShellError {
            throw error
        } catch {
            // Handle a failure to even launch the Git tool by synthesizing a result that we can wrap an error around.
            let result = AsyncProcessResult(
                arguments: process.arguments,
                environment: process.environment,
                exitStatus: .terminated(code: -1),
                output: .failure(error),
                stderrOutput: .failure(error)
            )
            throw GitShellError(result: result)
        }
    }

    // MARK: - LFS Support

    private func shouldSkipLFSOperations() -> Bool {
        guard let value = Git.environmentBlock["GIT_LFS_SKIP_SMUDGE"]?.lowercased() else {
            return false
        }

        switch value {
        case "", "0", "false", "no", "off":
            return false
        default:
            return true
        }
    }

    /// Checks if git-lfs is installed
    /// - Returns: true if git-lfs is available
    func isGitLFSInstalled() throws -> Bool {
        try self.cachedIsGitLFSInstalled.memoize {
            do {
                _ = try self.run(["lfs", "version"])
                return true
            } catch let error as CancellationError {
                throw error
            } catch is GitShellError {
                return false
            }
        }
    }

    /// Fetches LFS objects for a bare repository.
    ///
    /// - Parameters:
    ///   - path: Path to the bare repository
    ///   - revision: The revision whose objects to fetch, or `nil` for the default ref
    /// - Throws: GitLFSError if git-lfs is not installed or fetch fails
    ///
    /// - Important: This intentionally does NOT use the `--all` flag. Using `--all` fetches
    ///   LFS objects for all refs/commits in history, which fails with 404 errors when
    ///   historical LFS objects have been deleted or pruned from the server (a common
    ///   practice for large repositories to save storage). Instead, objects for the default
    ///   ref are fetched up front, and those for any other revision on checkout.
    @discardableResult
    func fetchLFS(at path: AbsolutePath, revision: String? = nil) throws -> String {
        guard !self.shouldSkipLFSOperations() else {
            return ""
        }
        guard try self.isGitLFSInstalled() else {
            throw GitLFSError.notInstalled
        }
        do {
            // DO NOT add --all here. See documentation above for why.
            // Address the bare repository explicitly via `--git-dir` (rather than discovery
            // with `-C`) so this keeps working under `safe.bareRepository=explicit`.
            let refArguments = revision.map { ["origin", $0] } ?? []
            return try self.run(gitLocationArguments(path.pathString, bare: true) + ["lfs", "fetch"] + refArguments)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw GitLFSError.fetchFailed(underlyingError: error)
        }
    }

    /// Pulls LFS files in a working copy
    /// - Parameter path: Path to the working copy
    /// - Throws: GitLFSError if git-lfs is not installed or pull fails
    func pullLFS(at path: AbsolutePath) throws {
        guard !self.shouldSkipLFSOperations() else {
            return
        }
        guard try self.isGitLFSInstalled() else {
            throw GitLFSError.notInstalled
        }
        do {
            _ = try self.run(["-C", path.pathString, "lfs", "pull"])
        } catch let error as CancellationError {
            throw error
        } catch {
            throw GitLFSError.pullFailed(underlyingError: error)
        }
    }
}

/// HTTP transport timeouts that SwiftPM injects into every `git` invocation to
/// time out connections to remotes that become unreachable during a checkout.
/// Git defaults these values to 'unlimited', which means that without these overrides
/// losing connection to a remote mid-checkout could cause the checkout to stall indefinitely.
///
/// Users who need different values should set `SWIFTPM_GIT_LOW_SPEED_TIMEOUTS_DISABLED=1`
/// to suppress the injection entirely and then configure `http.lowSpeedLimit` / `http.lowSpeedTime`
/// in their own `~/.gitconfig`, which `git` reads on every invocation.
internal enum GitNetworkTimeoutDefaults {
    static let lowSpeedLimitBytesPerSecond = 1024
    static let lowSpeedTimeSeconds = 60
}

/// Returns `git -c key=value` argument pairs that bound the HTTP network
/// operations of any subsequent `git` subcommand.
///
/// Returns an empty array when `SWIFTPM_GIT_LOW_SPEED_TIMEOUTS_DISABLED` is set to a
/// truthy value (`1`, `true`, `yes`, `on`), restoring the historical
/// "wait forever" behaviour for users who explicitly opt out.
internal func gitNetworkTimeoutOverrides(environment: Environment) -> [String] {
    if let raw = environment[ConfigurableEnvVar.SWIFTPM_GIT_LOW_SPEED_TIMEOUTS_DISABLED]?.lowercased(),
       ["1", "true", "yes", "on"].contains(raw) {
        return []
    }

    return [
        "-c", "http.lowSpeedLimit=\(GitNetworkTimeoutDefaults.lowSpeedLimitBytesPerSecond)",
        "-c", "http.lowSpeedTime=\(GitNetworkTimeoutDefaults.lowSpeedTimeSeconds)",
    ]
}

/// Builds the leading `git` arguments that point at a repository on disk.
///
/// A working tree is addressed with `-C`, letting git discover the working tree and its `.git`
/// directory. A bare repository keeps the same `-C` working directory but *also* names the git
/// directory explicitly via `--git-dir` rather than relying on discovery. This keeps SwiftPM
/// working under `safe.bareRepository=explicit`.
internal func gitLocationArguments(_ path: String, bare: Bool) -> [String] {
    bare ? ["-C", path, "--git-dir", path] : ["-C", path]
}

// MARK: - GitRepositoryProvider

/// A `git` repository provider.
public struct GitRepositoryProvider: RepositoryProvider, Cancellable {
    private let cancellator: Cancellator
    private let git: GitShellHelper

    private let repositoryCache = ThreadSafeKeyValueStore<String, Repository>()

    public init() {
        // helper to cancel outstanding processes
        self.cancellator = Cancellator(observabilityScope: .none)
        // helper to abstract shelling out to git
        self.git = GitShellHelper(cancellator: cancellator)
    }

    @discardableResult
    private func callGit(
        _ args: [String],
        environment: Environment = .init(Git.environmentBlock),
        repository: RepositorySpecifier,
        failureMessage: String = "",
        progress: FetchProgress.Handler? = nil
    ) throws -> String {
        if let progress {
            var stdoutBytes: [UInt8] = [], stderrBytes: [UInt8] = []
            do {
                // Capture stdout and stderr from the Git subprocess invocation, but also pass along stderr to the
                // handler. We count on it being line-buffered.
                let outputHandler = AsyncProcess.OutputRedirection.stream(stdout: { stdoutBytes += $0 }, stderr: {
                    stderrBytes += $0
                    gitFetchStatusFilter($0, progress: progress)
                })
                return try self.git.run(
                    args + ["--progress"],
                    environment: environment,
                    outputRedirection: outputHandler
                )
            } catch let error as GitShellError {
                let result = AsyncProcessResult(
                    arguments: error.result.arguments,
                    environment: error.result.environment,
                    exitStatus: error.result.exitStatus,
                    output: .success(stdoutBytes),
                    stderrOutput: .success(stderrBytes)
                )
                throw GitCloneError(repository: repository, message: failureMessage, result: result)
            }
        } else {
            do {
                return try self.git.run(args, environment: environment)
            } catch let error as GitShellError {
                throw GitCloneError(repository: repository, message: failureMessage, result: error.result)
            }
        }
    }

    @discardableResult
    private func callGit(
        _ args: String...,
        environment: Environment = .init(Git.environmentBlock),
        repository: RepositorySpecifier,
        failureMessage: String = "",
        progress: FetchProgress.Handler? = nil
    ) throws -> String {
        try callGit(
            args.map { $0 },
            environment: environment,
            repository: repository,
            failureMessage: failureMessage,
            progress: progress
        )
    }

    private func clone(
        _ repository: RepositorySpecifier,
        _ origin: String,
        _ destination: String,
        _ options: [String],
        progress: FetchProgress.Handler? = nil
    ) throws {
        let invocation: [String] = [
            "clone",
            // Enable symbolic links for Windows support.
            "-c", "core.symlinks=true",
            // Disable fsmonitor to avoid spawning a monitor process.
            "-c", "core.fsmonitor=false",
            // Enable long path support on Windows as otherwise we are limited
            // to 261 characters in the complete path.
            "-c", "core.longpaths=true",
        ] + options + [origin, destination]

        try self.callGit(
            invocation,
            repository: repository,
            failureMessage: "Failed to clone repository \(repository.location)",
            progress: progress
        )
    }

    public func fetch(
        repository: RepositorySpecifier,
        to path: Basics.AbsolutePath,
        progressHandler: FetchProgress.Handler? = nil
    ) async throws {
        // Perform a bare clone.
        //
        // NOTE: We intentionally do not create a shallow clone here; the
        // expected cost of iterative updates on a full clone is less than on a
        // shallow clone.
        guard !localFileSystem.exists(path) else {
            throw InternalError("\(path) already exists")
        }

        try self.clone(
            repository,
            repository.location.gitURL,
            path.pathString,
            ["--mirror"],
            progress: progressHandler
        )

        // Auto-detect and fetch LFS objects if repository uses LFS
        let repo = GitRepository(git: self.git, path: path, isWorkingRepo: false)
        try repo.fetchLFSIfNecessary()
    }

    public func isValidDirectory(_ directory: Basics.AbsolutePath) throws -> Bool {
        // A working tree is found via discovery (`-C`). A bare repository is refused by
        // discovery when the user sets `safe.bareRepository=explicit`, so fall back to
        // addressing the directory as an explicit git directory, which that setting permits.
        do {
            let result = try self.git.run(["-C", directory.pathString, "rev-parse", "--git-dir"])
            return result == ".git" || result == "." || result == directory.pathString
        } catch let error as GitShellError {
            let isBareRepository: String
            do {
                isBareRepository = try self.git.run(
                    gitLocationArguments(directory.pathString, bare: true) + ["rev-parse", "--is-bare-repository"]
                )
            } catch is GitShellError {
                throw error
            }
            if isBareRepository == "true" {
                return true
            }
            throw error
        }
    }

    public func isValidDirectory(_ directory: Basics.AbsolutePath, for repository: RepositorySpecifier) throws -> Bool {
        let remoteURL: String
        do {
            remoteURL = try self.git.run(["-C", directory.pathString, "config", "--get", "remote.origin.url"])
        } catch let error as GitShellError {
            // Discovery is refused for a bare repository under `safe.bareRepository=explicit`,
            // so git exits non-zero without reading the config; re-read it with the directory
            // named as an explicit git directory.
            do {
                remoteURL = try self.git.run(
                    gitLocationArguments(directory.pathString, bare: true) + ["config", "--get", "remote.origin.url"]
                )
            } catch is GitShellError {
                throw error
            }
        }
        return CanonicalPackageURL(remoteURL) == CanonicalPackageURL(repository.url)
    }

    public func copy(from sourcePath: Basics.AbsolutePath, to destinationPath: Basics.AbsolutePath) throws {
        try localFileSystem.copy(from: sourcePath, to: destinationPath)
    }

    public func open(repository: RepositorySpecifier, at path: Basics.AbsolutePath) -> Repository {
        let key = "\(repository)@\(path)"
        return self.repositoryCache.memoize(key) {
            GitRepository(git: self.git, path: path, isWorkingRepo: false)
        }
    }

    public func createWorkingCopy(
        repository: RepositorySpecifier,
        sourcePath: Basics.AbsolutePath,
        at destinationPath: Basics.AbsolutePath,
        editable: Bool
    ) async throws -> WorkingCheckout {
        if editable {
            // For editable clones, i.e. the user is expected to directly work on them, first we create
            // a clone from our cache of repositories and then we replace the remote to the one originally
            // present in the bare repository.

            try self.clone(
                repository,
                sourcePath.pathString,
                destinationPath.pathString,
                ["--no-checkout"]
            )

            // The default name of the remote.
            let origin = "origin"
            // In destination repo remove the remote which will be pointing to the source repo.
            let clone = GitRepository(git: self.git, path: destinationPath)
            // Set the original remote to the new clone.
            try clone.setURL(remote: origin, url: repository.location.gitURL)
            // FIXME: This is unfortunate that we have to fetch to update remote's data.
            try await clone.fetch()
        } else {
            // Clone using a shared object store with the canonical copy.
            //
            // We currently expect using shared storage here to be safe because we
            // only ever expect to attempt to use the working copy to materialize a
            // revision we selected in response to dependency resolution, and if we
            // re-resolve such that the objects in this repository changed, we would
            // only ever expect to get back a revision that remains present in the
            // object storage.

            try self.clone(
                repository,
                sourcePath.pathString,
                destinationPath.pathString,
                ["--shared", "--no-checkout"]
            )
        }
        return try self.openWorkingCopy(at: destinationPath)
    }

    public func workingCopyExists(at path: Basics.AbsolutePath) throws -> Bool {
        guard localFileSystem.exists(path) else {
            throw InternalError("\(path) does not exist")
        }

        let repo = GitRepository(git: self.git, path: path)
        return try repo.checkoutExists()
    }

    public func openWorkingCopy(at path: Basics.AbsolutePath) throws -> WorkingCheckout {
        GitRepository(git: self.git, path: path)
    }

    public func cancel(deadline: DispatchTime) throws {
        try self.cancellator.cancel(deadline: deadline)
    }
}

// MARK: - GitRepository

// FIXME: Currently, this class is serving two goals, it is the Repository
// interface used by `RepositoryProvider`, but is also a class which can be
// instantiated directly against non-RepositoryProvider controlled
// repositories. This may prove inconvenient if what is currently `Repository`
// becomes inconvenient or incompatible with the ideal interface for this
// class. It is possible we should rename `Repository` to something more
// abstract, and change the provider to just return an adaptor around this
// class.
//
/// A basic Git repository in the local file system (almost always a clone of a remote).  This class is thread safe.
public final class GitRepository: Repository, WorkingCheckout {
    /// A hash object.
    public struct Hash: Hashable {
        // FIXME: We should optimize this representation.
        let bytes: ByteString

        /// Create a hash from the given hexadecimal representation.
        ///
        /// - Returns; The hash, or nil if the identifier is invalid.
        public init?(_ identifier: String) {
            self.init(asciiBytes: ByteString(encodingAsUTF8: identifier).contents)
        }

        /// Create a hash from the given ASCII bytes.
        ///
        /// - Returns; The hash, or nil if the identifier is invalid.
        init?<C: Collection>(asciiBytes bytes: C) where C.Iterator.Element == UInt8 {
            // 40 characters for SHA-1 repositories, 64 for SHA-256.
            if bytes.count != 40 && bytes.count != 64 {
                return nil
            }
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "0") ... UInt8(ascii: "9"),
                     UInt8(ascii: "a") ... UInt8(ascii: "z"):
                    continue
                default:
                    return nil
                }
            }
            self.bytes = ByteString(bytes)
        }
    }

    /// A commit object.
    public struct Commit: Equatable {
        /// The object hash.
        public let hash: Hash

        /// The tree contained in the commit.
        public let tree: Hash
    }

    /// A tree object.
    public struct Tree {
        public enum Location: Hashable {
            case hash(Hash)
            case tag(String)
        }

        public struct Entry {
            public enum EntryType {
                case blob
                case commit
                case executableBlob
                case symlink
                case tree

                init?(mode: Int) {
                    // Although the mode is a full UNIX mode mask, there are
                    // only a limited set of allowed values.
                    switch mode {
                    case 0o040000:
                        self = .tree
                    case 0o100644:
                        self = .blob
                    case 0o100755:
                        self = .executableBlob
                    case 0o120000:
                        self = .symlink
                    case 0o160000:
                        self = .commit
                    default:
                        return nil
                    }
                }
            }

            /// The object location.
            public let location: Location

            /// The type of object referenced.
            public let type: EntryType

            /// The name of the object.
            public let name: String
        }

        /// The object location.
        public let location: Location

        /// The list of contents.
        public let contents: [Entry]
    }

    /// The path of the repository in the local file system.
    public let path: AbsolutePath

    /// Concurrent queue to execute git cli on.
    private let git: GitShellHelper

    // lock to protect concurrent modifications to the repository
    private let lock = NSLock()

    /// If this repo is a work tree repo (checkout) as opposed to a bare repo.
    private let isWorkingRepo: Bool

    /// Dictionary for memoizing results of git calls that are not expected to change.
    private var cachedHashes = ThreadSafeKeyValueStore<String, Hash>()
    private var cachedBlobs = ThreadSafeKeyValueStore<Hash, ByteString>()
    private var cachedTrees = ThreadSafeKeyValueStore<String, Tree>()
    private var cachedTags = ThreadSafeBox<[String]?>()
    private var cachedBranches = ThreadSafeBox<[String]?>()
    private var cachedIsBareRepo = ThreadSafeBox<Bool?>()
    private var cachedHasSubmodules = ThreadSafeBox<Bool?>()
    private var cachedHasLFS = ThreadSafeBox<Bool?>()

    public convenience init(path: AbsolutePath, isWorkingRepo: Bool = true, cancellator: Cancellator? = .none) {
        // used in one-off operations on git repo, as such the terminator is not ver important
        let cancellator = cancellator ?? Cancellator(observabilityScope: .none)
        let git = GitShellHelper(cancellator: cancellator)
        self.init(git: git, path: path, isWorkingRepo: isWorkingRepo)
    }

    fileprivate init(git: GitShellHelper, path: AbsolutePath, isWorkingRepo: Bool = true) {
        self.git = git
        self.path = path
        self.isWorkingRepo = isWorkingRepo
        assert({
            // Ignore if we couldn't run popen for some reason.
            (try? self.isBare() != isWorkingRepo) ?? true
        }())
    }

    /// The arguments that point `git` at this repository. See `gitLocationArguments`.
    private var repositoryLocationArguments: [String] {
        gitLocationArguments(self.path.pathString, bare: !self.isWorkingRepo)
    }

    /// Private function to invoke the Git tool with its default environment and given set of arguments, specifying the
    /// path of the repository as the one to operate on.  The specified failure message is used only in case of error.
    /// This function waits for the invocation to finish and returns the output as a string.
    @discardableResult
    private func callGit(
        _ args: String...,
        environment: Environment = .init(Git.environmentBlock),
        failureMessage: String = "",
        progress: FetchProgress.Handler? = nil
    ) throws -> String {
        if let progress {
            var stdoutBytes: [UInt8] = [], stderrBytes: [UInt8] = []
            do {
                // Capture stdout and stderr from the Git subprocess invocation, but also pass along stderr to the
                // handler. We count on it being line-buffered.
                let outputHandler = AsyncProcess.OutputRedirection.stream(stdout: { stdoutBytes += $0 }, stderr: {
                    stderrBytes += $0
                    gitFetchStatusFilter($0, progress: progress)
                })
                return try self.git.run(
                    self.repositoryLocationArguments + args,
                    environment: environment,
                    outputRedirection: outputHandler
                )
            } catch let error as GitShellError {
                let result = AsyncProcessResult(
                    arguments: error.result.arguments,
                    environment: error.result.environment,
                    exitStatus: error.result.exitStatus,
                    output: .success(stdoutBytes),
                    stderrOutput: .success(stderrBytes))
                throw GitRepositoryError(path: self.path, message: failureMessage, result: result)
            }
        } else {
            do {
                return try self.git.run(self.repositoryLocationArguments + args, environment: environment)
            } catch let error as GitShellError {
                throw GitRepositoryError(path: self.path, message: failureMessage, result: error.result)
            }
        }
    }

    /// Changes URL for the remote.
    ///
    /// - parameters:
    ///   - remote: The name of the remote to operate on. It should already be present.
    ///   - url: The new url of the remote.
    public func setURL(remote: String, url: String) throws {
        // use barrier for write operations
        try self.lock.withLock {
            try callGit(
                "remote",
                "set-url",
                remote,
                url,
                failureMessage: "Couldn’t set the URL of the remote ‘\(remote)’ to ‘\(url)’"
            )
        }
    }

    /// Gets the current list of remotes of the repository.
    ///
    /// - Returns: An array of tuple containing name and url of the remote.
    public func remotes() throws -> [(name: String, url: String)] {
        try self.lock.withLock {
            // Get the remote names.
            let remoteNamesOutput = try callGit(
                "remote",
                failureMessage: "Couldn’t get the list of remotes"
            )
            let remoteNames = remoteNamesOutput.split(whereSeparator: { $0.isNewline }).map(String.init)
            return try remoteNames.map { name in
                // For each remote get the url.
                let url = try callGit(
                    "config",
                    "--get",
                    "remote.\(name).url",
                    failureMessage: "Couldn’t get the URL of the remote ‘\(name)’"
                )
                return (name, url)
            }
        }
    }

    // MARK: Helpers for package search functionality

    public func getDefaultBranch() throws -> String {
        try callGit("rev-parse", "--abbrev-ref", "HEAD", failureMessage: "Couldn’t get the default branch")
    }

    public func getBranches() throws -> [String] {
        try self.lock.withLock {
            try self.cachedBranches.memoize {
                let branches = try callGit("branch", "-l", failureMessage: "Couldn’t get the list of branches")
                return branches.split(whereSeparator: { $0.isNewline }).map { $0.dropFirst(2) }.map(String.init)
            }
        }
    }

    // MARK: Helpers for SBOM functionality
    public func getCurrentBranch() throws -> String? {
        try self.lock.withLock {
            let branch = try callGit(
                "rev-parse",
                "--abbrev-ref",
                "HEAD",
                failureMessage: "Couldn't get the current branch"
            )
            // Return nil if in detached HEAD state
            return branch == "HEAD" ? nil : branch
        }
    }

    public func getRemote(for branch: String) throws -> (name: String, url: String)? {
        try self.lock.withLock {
            guard let remoteName = try? callGit(
                "config",
                "--get",
                "branch.\(branch).remote",
                failureMessage: "Couldn't get remote for branch '\(branch)'"
            ) else {
                return nil
            }

            let url = try callGit(
                "config",
                "--get",
                "remote.\(remoteName).url",
                failureMessage: "Couldn't get URL for remote '\(remoteName)'"
            )

            return (name: remoteName, url: url)
        }
    }


    // MARK: Repository Interface

    /// Runs blocking git work on a dedicated thread, off the concurrency pool.
    private func runOnDedicatedThread<T: Sendable>(
        _ name: String,
        _ body: @Sendable @escaping () throws -> T
    ) async throws -> T {
        try await Task.detachNewThread(name: name) {
            Result(catching: body)
        }.get()
    }

    /// Returns the tags present in repository.
    public func getTags() throws -> [String] {
        // Get the contents using `ls-tree`.
        try self.lock.withLock {
            try self.cachedTags.memoize {
                let tagList = try callGit(
                    "tag",
                    "-l",
                    failureMessage: "Couldn’t get the list of tags"
                )
                return tagList.split(whereSeparator: { $0.isNewline }).map(String.init)
            }
        }
    }

    public func getTags() async throws -> [String] {
        try await runOnDedicatedThread("git-getTags") {
            try self.getTags()
        }
    }

    public func resolveRevision(tag: String) throws -> Revision {
        try Revision(identifier: self.resolveHash(treeish: tag, type: "commit").bytes.description)
    }

    public func resolveRevision(identifier: String) throws -> Revision {
        try Revision(identifier: self.resolveHash(treeish: identifier, type: "commit").bytes.description)
    }

    public func fetch() throws {
        try self.fetch(progress: nil)
    }

    public func fetch(progress: FetchProgress.Handler? = nil) throws {
        // use barrier for write operations
        try self.lock.withLock {
            try callGit(
                "remote",
                "-v",
                "update",
                "-p",
                failureMessage: "Couldn’t fetch updates from remote repositories",
                progress: progress
            )
            self.cachedTags.clear()
            self.cachedHasLFS.clear()  // Clear LFS cache on fetch
            try self.fetchLFSIfNecessaryWithoutLock()
        }
    }

    public func fetch(progress: FetchProgress.Handler? = nil) async throws {
        try await runOnDedicatedThread("git-fetch") {
            try self.fetch(progress: progress)
        }
    }

    public func hasUncommittedChanges() -> Bool {
        // Only a working repository can have changes.
        guard self.isWorkingRepo else { return false }
        return self.lock.withLock {
            guard let result = try? callGit("status", "-s") else {
                return false
            }
            return !result.isEmpty
        }
    }

    public func hasUncommittedChanges() async throws -> Bool {
        try await runOnDedicatedThread("git-hasUncommittedChanges") {
            self.hasUncommittedChanges()
        }
    }

    public func openFileView(revision: Revision) throws -> FileSystem {
        try GitFileSystemView(repository: self, revision: revision)
    }

    public func openFileView(tag: String) throws -> FileSystem {
        try GitFileSystemView(repository: self, tag: tag)
    }

    // MARK: Working Checkout Interface

    public func hasUnpushedCommits() throws -> Bool {
        try self.lock.withLock {
            let hasOutput = try callGit(
                "log",
                "--branches",
                "--not",
                "--remotes",
                failureMessage: "Couldn’t check for unpushed commits"
            ).isEmpty
            return !hasOutput
        }
    }

    public func getCurrentRevision() throws -> Revision {
        try self.lock.withLock {
            try Revision(identifier: callGit(
                "rev-parse",
                "--verify",
                "HEAD",
                failureMessage: "Couldn’t get current revision"
            ))
        }
    }

    public func getCurrentRevision() async throws -> Revision {
        try await runOnDedicatedThread("git-getCurrentRevision") {
            try self.getCurrentRevision()
        }
    }

    public func getCurrentTag() -> String? {
        self.lock.withLock {
            try? callGit(
                "describe",
                "--exact-match",
                "--tags",
                failureMessage: "Couldn’t get current tag"
            )
        }
    }

    public func getCurrentTag() async throws -> String? {
        try await runOnDedicatedThread("git-getCurrentTag") {
            self.getCurrentTag()
        }
    }

    public func checkout(tag: String) throws {
        // FIXME: Audit behavior with off-branch tags in remote repositories, we
        // may need to take a little more care here.
        // use barrier for write operations
        try self.lock.withLock {
            try self.checkoutWithoutLock(tag) {
                try callGit(
                    "reset",
                    "--hard",
                    tag,
                    failureMessage: "Couldn’t check out tag ‘\(tag)’"
                )
            }
        }
    }

    public func checkout(revision: Revision) throws {
        // FIXME: Audit behavior with off-branch tags in remote repositories, we
        // may need to take a little more care here.
        // use barrier for write operations
        try self.lock.withLock {
            try self.checkoutWithoutLock(revision.identifier) {
                // `-q` suppresses git's detached-HEAD "orphaned commit" advisory. Beyond silencing
                // noise, that advisory walks every ref to compute reachability, which aborts the
                // checkout with `fatal: bad object <ref>` if any remote-tracking ref is left dangling
                // (e.g. an upstream branch was deleted and its tip was pruned from the shared object
                // store).
                try callGit(
                    "checkout",
                    "-q",
                    "-f",
                    revision.identifier,
                    failureMessage: "Couldn’t check out revision ‘\(revision.identifier)’"
                )
            }
        }
    }

    /// Runs `checkout` to move the working tree to `treeish`, then brings its submodules and LFS files in line.
    private func checkoutWithoutLock(_ treeish: String, using checkout: () throws -> Void) throws {
        let hasLFS = try self.gitAttributesTrackLFS(at: treeish)
        // The smudge filter reads LFS objects from the shared object store, which only holds
        // those for its default ref.
        if hasLFS, let alternateRepositoryPath = self.alternateObjectStoreRepositoryPath() {
            try self.git.fetchLFS(at: alternateRepositoryPath, revision: treeish)
        }
        try checkout()
        self.cachedHasLFS.put(hasLFS)
        try self.updateSubmoduleAndCleanIfNecessary()
        if hasLFS {
            try self.git.pullLFS(at: self.path)
        }
    }

    internal func isBare() throws -> Bool {
        return try self.cachedIsBareRepo.memoize(body: {
            let output = try callGit(
                "rev-parse",
                "--is-bare-repository",
                failureMessage: "Couldn’t test for bare repository"
            )

            return output == "true"
        })
    }

    internal func checkoutExists() throws -> Bool {
        return try !self.isBare()
    }

    /// Checks if the repository uses Git LFS by examining .gitattributes
    /// - Returns: true if the repository has LFS-tracked files
    func hasLFSTrackedFiles() throws -> Bool {
        try self.lock.withLock {
            try self.hasLFSTrackedFilesWithoutLock()
        }
    }

    private func hasLFSTrackedFilesWithoutLock() throws -> Bool {
        try self.cachedHasLFS.memoize {
            try self.gitAttributesTrackLFS(at: "HEAD")
        }
    }

    private func gitAttributesTrackLFS(at treeish: String) throws -> Bool {
        do {
            let output = try callGit(
                "cat-file", "-p", "\(treeish):.gitattributes",
                failureMessage: "Failed to read .gitattributes"
            )
            return output.components(separatedBy: "\n").contains { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else {
                    return false
                }
                return trimmed.split(whereSeparator: \.isWhitespace).contains { $0 == "filter=lfs" }
            }
        } catch let error as CancellationError {
            throw error
        } catch is GitRepositoryError {
            return false
        }
    }

    func hasLFSTrackedFiles() async throws -> Bool {
        try await runOnDedicatedThread("git-hasLFS") {
            try self.hasLFSTrackedFiles()
        }
    }

    /// Clears the cached LFS detection result
    func clearLFSCache() {
        cachedHasLFS.clear()
    }

    fileprivate func fetchLFSIfNecessary() throws {
        try self.lock.withLock {
            try self.fetchLFSIfNecessaryWithoutLock()
        }
    }

    private func fetchLFSIfNecessaryWithoutLock() throws {
        guard !self.isWorkingRepo else { return }
        guard try self.hasLFSTrackedFilesWithoutLock() else { return }
        _ = try self.git.fetchLFS(at: self.path)
    }

    private func updateSubmoduleAndCleanIfNecessary() throws {
        if self.cachedHasSubmodules.memoizeOptional(body: {
            localFileSystem.exists(self.path.appending(".gitmodules")) ? true : nil
        }) ?? false {
            try self.updateSubmoduleAndCleanNotOnQueue()
        }
    }

    /// Initializes and updates the submodules, if any, and cleans left over the files and directories using git-clean.
    private func updateSubmoduleAndCleanNotOnQueue() throws {
        try self.callGit(
            "submodule",
            "update",
            "--init",
            "--recursive",
            failureMessage: "Couldn’t update repository submodules"
        )
        try self.callGit(
            "clean",
            "-ffdx",
            failureMessage: "Couldn’t clean repository submodules"
        )
    }

    /// Returns true if a revision exists.
    public func exists(revision: Revision) -> Bool {
        let output = try? callGit("rev-parse", "--verify", "\(revision.identifier)^{commit}")
        return output != nil
    }

    public func checkout(newBranch: String) throws {
        guard self.isWorkingRepo else {
            throw InternalError("This operation is only valid in a working repository")
        }
        // use barrier for write operations
        try self.lock.withLock {
            try callGit(
                "checkout",
                "-b",
                newBranch,
                failureMessage: "Couldn’t check out new branch ‘\(newBranch)’"
            )
        }
    }

    public func archive(to path: AbsolutePath) throws {
        guard self.isWorkingRepo else {
            throw InternalError("This operation is only valid in a working repository")
        }

        try self.lock.withLock {
            let prefix = "\(path.basenameWithoutExt)/"
            try callGit(
                "archive",
                "--format",
                "zip",
                "--prefix",
                prefix,
                "--output",
                path.pathString,
                "HEAD",
                failureMessage: "Couldn’t create an archive"
            )

            // `git archive` does not include the contents of submodules, so
            // archive each submodule separately and merge the results.
            try self.archiveSubmodules(into: path, prefix: prefix)
        }
    }

    /// Merges the contents of the repository's submodules into a source archive
    /// previously created by `archive(to:)`.
    ///
    /// `git archive` records submodules as empty directories, so without this
    /// step the archive would be missing the submodule sources.
    private func archiveSubmodules(into archivePath: AbsolutePath, prefix: String) throws {
        // List the initialized submodules, recursing into nested ones.
        // `$sha1` is the commit of the submodule recorded in the superproject.
        let listing = try callGit(
            "submodule",
            "foreach",
            "--recursive",
            "--quiet",
            "echo $path $sha1",
            failureMessage: "Couldn’t list repository submodules"
        )
        let submodules: [(path: String, sha: String)] = listing.split(separator: "\n").compactMap { line in
            // The SHA is always the last whitespace-separated field, which keeps
            // this working for submodule paths that contain spaces.
            let fields = line.split(separator: " ")
            guard fields.count >= 2, let sha = fields.last, sha.count == 40 else {
                return nil
            }
            return (fields.dropLast().joined(separator: " "), String(sha))
        }
        guard !submodules.isEmpty else {
            return
        }

        #if os(Windows)
        throw StringError(
            "Cannot create a source archive: archiving repositories with submodules is not supported on Windows"
        )
        #else
        let envSearchPaths = getEnvSearchPaths(
            pathString: Environment.current[.path],
            currentWorkingDirectory: .none
        )
        guard let unzip = lookupExecutablePath(filename: "unzip", searchPaths: envSearchPaths),
              let zip = lookupExecutablePath(filename: "zip", searchPaths: envSearchPaths)
        else {
            throw StringError(
                "Cannot create a source archive: the 'unzip' and 'zip' tools are required to archive repositories with submodules"
            )
        }

        try withTemporaryDirectory { temporaryDirectory in
            let stagingDirectory = temporaryDirectory.appending("staging")
            try localFileSystem.createDirectory(stagingDirectory)

            // Extract the main archive into the staging directory.
            try self.runTool(unzip, arguments: ["-q", "-o", archivePath.pathString, "-d", stagingDirectory.pathString])

            // Archive each submodule at the commit recorded in the superproject
            // and extract it into the staging directory.
            for (index, submodule) in submodules.enumerated() {
                let submoduleArchivePath = temporaryDirectory.appending("submodule-\(index).zip")
                let submoduleRepository = GitRepository(
                    git: self.git,
                    path: self.path.appending(submodule.path)
                )
                try submoduleRepository.archiveSingle(
                    to: submoduleArchivePath,
                    prefix: "\(prefix)\(submodule.path)/",
                    revision: submodule.sha
                )
                try self.runTool(
                    unzip,
                    arguments: ["-q", "-o", submoduleArchivePath.pathString, "-d", stagingDirectory.pathString]
                )
            }

            // Recreate the archive from the merged staging directory.
            try self.runTool(
                zip,
                arguments: ["-qry", archivePath.pathString, String(prefix.dropLast())],
                workingDirectory: stagingDirectory
            )
        }
        #endif
    }

    /// Creates a source archive of a single repository without descending into
    /// its submodules.
    private func archiveSingle(to path: AbsolutePath, prefix: String, revision: String) throws {
        guard self.isWorkingRepo else {
            throw InternalError("This operation is only valid in a working repository")
        }

        try self.lock.withLock {
            try callGit(
                "archive",
                "--format",
                "zip",
                "--prefix",
                prefix,
                "--output",
                path.pathString,
                revision,
                failureMessage: "Couldn’t create an archive"
            )
        }
    }

    /// Runs a command-line tool synchronously, throwing if it exits non-zero.
    private func runTool(
        _ tool: AbsolutePath,
        arguments: [String],
        workingDirectory: AbsolutePath? = nil
    ) throws {
        let process = Foundation.Process()
        process.executableURL = URL(fileURLWithPath: tool.pathString)
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory.asURL
        }
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw StringError("Command '\(tool.basename)' exited with status \(process.terminationStatus)")
        }
    }

    /// Returns true if there is an alternative object store in the repository and it is valid.
    public func isAlternateObjectStoreValid(expected: AbsolutePath) -> Bool {
        self.alternateObjectStoreRepositoryPath() == expected
    }

    private func alternateObjectStoreRepositoryPath() -> AbsolutePath? {
        let objectStoreFile = self.path.appending(components: ".git", "objects", "info", "alternates")
        guard let bytes = try? localFileSystem.readFileContents(objectStoreFile) else {
            return nil
        }
        let split = bytes.contents.split(separator: UInt8(ascii: "\n"), maxSplits: 1, omittingEmptySubsequences: false)
        guard let firstLine = ByteString(split[0]).validDescription else {
            return nil
        }
        guard let objectsPath = try? AbsolutePath(validating: firstLine), localFileSystem.isDirectory(objectsPath) else {
            return nil
        }
        return objectsPath.parentDirectory
    }

    /// Returns true if the file at `path` is ignored by `git`
    public func areIgnored(_ paths: [Basics.AbsolutePath]) throws -> [Bool] {
        try self.lock.withLock {
            let stringPaths = paths.map(\.pathString)

            let output: String
            do {
                output = try self.git.run(self.repositoryLocationArguments + ["check-ignore"] + stringPaths)
            } catch let error as GitShellError {
                guard error.result.exitStatus == .terminated(code: 1) else {
                    throw GitRepositoryError(
                        path: self.path,
                        message: "unable to check ignored files",
                        result: error.result
                    )
                }
                output = try error.result.utf8Output().spm_chomp()
            }

            return stringPaths.map(output.split(whereSeparator: { $0.isNewline }).map {
                let string = String($0).replacing("\\\\", with: "\\")
                if string.utf8.first == UInt8(ascii: "\"") {
                    return String(string.dropFirst(1).dropLast(1))
                }
                return string
            }.contains)
        }
    }

    // MARK: Git Operations

    /// Resolve a "treeish" to a concrete hash.
    ///
    /// Technically this method can accept much more than a "treeish", it maps
    /// to the syntax accepted by `git rev-parse`.
    public func resolveHash(treeish: String, type: String? = nil) throws -> Hash {
        let specifier: String
        if let type {
            specifier = treeish + "^{\(type)}"
        } else {
            specifier = treeish
        }
        return try self.lock.withLock {
            try self.cachedHashes.memoize(specifier) {
                let output = try callGit(
                    "rev-parse",
                    "--verify",
                    specifier,
                    failureMessage: "Couldn’t get revision ‘\(specifier)’"
                )
                guard let hash = Hash(output) else {
                    throw GitInterfaceError.malformedResponse("expected an object hash in \(output)")
                }
                return hash
            }
        }
    }

    /// Read the commit referenced by `hash`.
    public func readCommit(hash: Hash) throws -> Commit {
        // Currently, we just load the tree, using the typed `rev-parse` syntax.
        let treeHash = try resolveHash(treeish: hash.bytes.description, type: "tree")

        return Commit(hash: hash, tree: treeHash)
    }

    /// Read a tree object.
    public func readTree(location: Tree.Location) throws -> Tree {
        switch location {
        case .hash(let hash):
            return try self.readTree(hash: hash)
        case .tag(let tag):
            return try self.readTree(tag: tag)
        }
    }

    /// Read a tree object.
    public func readTree(hash: Hash) throws -> Tree {
        let hashString = hash.bytes.description
        return try self.lock.withLock {
            try self.cachedTrees.memoize(hashString) {
                let output = try callGit(
                    "ls-tree",
                    "-z",
                    hashString,
                    failureMessage: "Couldn’t read '\(hashString)'"
                )
                let entries = try self.parseTree(output)
                return Tree(location: .hash(hash), contents: entries)
            }
        }
    }

    public func readTree(tag: String) throws -> Tree {
        try self.lock.withLock {
            try self.cachedTrees.memoize(tag) {
                let output = try callGit(
                    "ls-tree",
                    "-z",
                    tag,
                    failureMessage: "Couldn’t read '\(tag)'"
                )
                let entries = try self.parseTree(output)
                return Tree(location: .tag(tag), contents: entries)
            }
        }
    }

    private func parseTree(_ text: String) throws -> [Tree.Entry] {
        var entries = [Tree.Entry]()
        // With -z, Git returns raw file names and separates tree entries with NUL.
        // File names can contain newlines, tabs, and characters that Git otherwise quotes.
        for entry in text.components(separatedBy: "\0") {
            // Ignore the empty component after the final NUL.
            if entry == "" { continue }

            // Each entry in the response should match:
            //
            //   `mode type hash\tname`
            //
            // where `mode` is the 6-byte octal file mode, `type` is a 4-byte or 6-byte
            // type ("blob", "tree", "commit"), `hash` is the 40-byte (SHA-1) or 64-byte
            // (SHA-256) hash, and the remainder of the entry is the file name.
            let bytes = ByteString(encodingAsUTF8: entry)
            let expectedBytesCount = 6 + 1 + 4 + 1 + 40 + 1
            guard bytes.count > expectedBytesCount,
                  bytes.contents[6] == UInt8(ascii: " "),
                  // Search for the second space since `type` is of variable length.
                  let secondSpace = bytes.contents[6 + 1 ..< bytes.contents.endIndex].firstIndex(of: UInt8(ascii: " ")),
                  bytes.contents[secondSpace] == UInt8(ascii: " "),
                  let tab = bytes.contents[(secondSpace + 1)...].firstIndex(of: UInt8(ascii: "\t"))
            else {
                throw GitInterfaceError.malformedResponse("unexpected tree entry '\(entry)' in '\(text)'")
            }

            // Compute the mode.
            let mode = bytes.contents[0 ..< 6].reduce(0) { (acc: Int, char: UInt8) in
                (acc << 3) | (Int(char) - Int(UInt8(ascii: "0")))
            }
            guard let type = Tree.Entry.EntryType(mode: mode),
                  let hash = Hash(asciiBytes: bytes.contents[(secondSpace + 1) ..< tab]),
                  let name = ByteString(bytes.contents[(tab + 1) ..< bytes.count]).validDescription
            else {
                throw GitInterfaceError.malformedResponse("unexpected tree entry '\(entry)' in '\(text)'")
            }

            entries.append(Tree.Entry(location: .hash(hash), type: type, name: name))
        }
        return entries
    }

    /// Read a blob object.
    func readBlob(hash: Hash) throws -> ByteString {
        try self.lock.withLock {
            try self.cachedBlobs.memoize(hash) {
                // Get the contents using `cat-file`.
                //
                // FIXME: We need to get the raw bytes back, not a String.
                let output = try callGit(
                    "cat-file",
                    "-p",
                    hash.bytes.description,
                    failureMessage: "Couldn’t read ‘\(hash.bytes.description)’"
                )
                return ByteString(encodingAsUTF8: output)
            }
        }
    }

    /// Read a symbolic link.
    func readLink(hash: Hash) throws -> String {
        return try callGit(
            "cat-file", "-p", String(describing: hash.bytes),
            failureMessage: "Couldn't read '\(String(describing: hash.bytes))'"
        )
    }
}

// MARK: - GitFileSystemView

/// A `git` file system view.
///
/// The current implementation is based on lazily caching data with no eviction
/// policy, and is very unoptimized.
private class GitFileSystemView: FileSystem {
    typealias Hash = GitRepository.Hash
    typealias Tree = GitRepository.Tree

    // MARK: Git Object Model

    // The map of loaded trees.
    var trees = ThreadSafeKeyValueStore<Tree.Location, Tree>()

    /// The underlying repository.
    let repository: GitRepository

    /// The root tree hash.
    // let root: GitRepository.Hash
    let root: Tree.Location

    init(repository: GitRepository, revision: Revision) throws {
        self.repository = repository
        self.root = try .hash(repository.readCommit(hash: Hash(revision.identifier)!).tree)
    }

    init(repository: GitRepository, tag: String) throws {
        self.repository = repository
        self.root = .tag(tag)
    }

    // MARK: FileSystem Implementations

    private func getEntry(_ path: TSCAbsolutePath) throws -> Tree.Entry? {
        // Walk the components resolving the tree (starting with a synthetic
        // root entry).
        var current = Tree.Entry(location: self.root, type: .tree, name: AbsolutePath.root.pathString)
        var currentPath = AbsolutePath.root
        for component in path.components {
            // Skip the root pseudo-component.
            if component == AbsolutePath.root.pathString { continue }

            currentPath = currentPath.appending(component: component)
            // We have a component to resolve, so the current entry must be a tree.
            guard current.type == .tree else {
                throw FileSystemError(.notDirectory, .init(currentPath))
            }

            // Fetch the tree.
            let tree = try self.getTree(current.location)

            // Search the tree for the component.
            //
            // FIXME: This needs to be optimized, somewhere.
            guard let index = tree.contents.firstIndex(where: { $0.name == component }) else {
                return nil
            }

            current = tree.contents[index]
        }

        return current
    }

    private func getTree(_ location: Tree.Location) throws -> Tree {
        // Check the cache.
        if let tree = trees[location] {
            return tree
        }

        // Otherwise, load it.
        let tree = try repository.readTree(location: location)
        self.trees[location] = tree
        return tree
    }

    func exists(_ path: TSCAbsolutePath, followSymlink: Bool) -> Bool {
        do {
            return try self.getEntry(path) != nil
        } catch {
            return false
        }
    }

    func isFile(_ path: TSCAbsolutePath) -> Bool {
        do {
            if let entry = try getEntry(path), entry.type != .tree {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    func isDirectory(_ path: TSCAbsolutePath) -> Bool {
        do {
            if let entry = try getEntry(path), entry.type == .tree {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    func isSymlink(_ path: TSCAbsolutePath) -> Bool {
        do {
            if let entry = try getEntry(path), entry.type == .symlink {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    func isExecutableFile(_ path: TSCAbsolutePath) -> Bool {
        if let entry = try? getEntry(path), entry.type == .executableBlob {
            return true
        }
        return false
    }

    func isReadable(_ path: TSCAbsolutePath) -> Bool {
        self.exists(path)
    }

    func isWritable(_: TSCAbsolutePath) -> Bool {
        false
    }

    public var currentWorkingDirectory: TSCAbsolutePath? {
        TSCAbsolutePath.root
    }

    func changeCurrentWorkingDirectory(to path: TSCAbsolutePath) throws {
        throw InternalError("changeCurrentWorkingDirectory not supported")
    }

    func getDirectoryContents(_ path: TSCAbsolutePath) throws -> [String] {
        guard let entry = try getEntry(path) else {
            throw FileSystemError(.noEntry, path)
        }
        guard entry.type == .tree else {
            throw FileSystemError(.notDirectory, path)
        }
        return try self.getTree(entry.location).contents.map(\.name)
    }

    func readFileContents(_ path: TSCAbsolutePath) throws -> ByteString {
        guard let entry = try getEntry(path) else {
            throw FileSystemError(.noEntry, path)
        }
        guard entry.type != .tree else {
            throw FileSystemError(.isDirectory, path)
        }
        guard case .hash(let hash) = entry.location else {
            throw InternalError("only hash locations supported")
        }
        switch entry.type {
        case .symlink:
            let path = try repository.readLink(hash: hash)
            return try readFileContents(AbsolutePath(validating: path))
        case .blob, .executableBlob:
            return try self.repository.readBlob(hash: hash)
        default:
            throw InternalError("unsupported git entry type \(entry.type) at path \(path)")
        }
    }

    // MARK: Unsupported methods.

    public var homeDirectory: TSCAbsolutePath {
        get throws {
            throw FileSystemError(.unsupported)
        }
    }

    public var cachesDirectory: TSCAbsolutePath? {
        nil
    }

    public var tempDirectory: TSCAbsolutePath {
        get throws {
            throw FileSystemError(.unsupported)
        }
    }

    func createDirectory(_ path: TSCAbsolutePath) throws {
        throw FileSystemError(.unsupported, path)
    }

    func createDirectory(_ path: TSCAbsolutePath, recursive: Bool) throws {
        throw FileSystemError(.unsupported, path)
    }

    func createSymbolicLink(_ path: TSCAbsolutePath, pointingAt destination: TSCAbsolutePath, relative: Bool) throws {
        throw FileSystemError(.unsupported, path)
    }

    func writeFileContents(_ path: TSCAbsolutePath, bytes: ByteString) throws {
        throw FileSystemError(.unsupported, path)
    }

    func removeFileTree(_ path: TSCAbsolutePath) throws {
        throw FileSystemError(.unsupported, path)
    }

    func chmod(_ mode: FileMode, path: TSCAbsolutePath, options: Set<FileMode.Option>) throws {
        throw FileSystemError(.unsupported, path)
    }

    func copy(from sourcePath: TSCAbsolutePath, to destinationPath: TSCAbsolutePath) throws {
        throw FileSystemError(.unsupported, sourcePath)
    }

    func move(from sourcePath: TSCAbsolutePath, to destinationPath: TSCAbsolutePath) throws {
        throw FileSystemError(.unsupported, sourcePath)
    }
}

// State of `GitFileSystemView` is protected with `ThreadSafeKeyValueStore`.
extension GitFileSystemView: @unchecked Sendable {}

// MARK: - Errors

extension AsyncProcessResult {
    fileprivate var combinedOutput: String {
        let stdout = (try? self.utf8Output()) ?? ""
        let stderr = (try? self.utf8stderrOutput()) ?? ""
        return stdout + stderr
    }
}

package struct GitShellError: Error, CustomStringConvertible {
    let result: AsyncProcessResult

    public var description: String {
        let output = self.result.combinedOutput.spm_chomp()
        let command = self.result.arguments.joined(separator: " ")
        return "Git command '\(command)' failed: \(output)"
    }
}

private enum GitInterfaceError: Swift.Error {
    /// This indicates a problem communicating with the `git` tool.
    case malformedResponse(String)

    /// This indicates that a fatal error was encountered
    case fatalError
}

/// Errors related to Git LFS operations
package enum GitLFSError: Error, CustomStringConvertible {
    case notInstalled
    case fetchFailed(underlyingError: Error)
    case pullFailed(underlyingError: Error)

    public var description: String {
        switch self {
        case .notInstalled:
            return """
                Git LFS is not installed.
                Install Git LFS to use packages with large files:
                  macOS:   brew install git-lfs && git lfs install
                  Ubuntu:  apt-get install git-lfs && git lfs install
                  Windows: https://git-lfs.github.com

                If using Xcode and git-lfs is already installed, you may need to make it
                accessible to Xcode's toolchain:
                  ln -s /usr/local/bin/git-lfs $(xcode-select -p)/usr/bin/git-lfs
                """
        case .fetchFailed(let error):
            return "Git LFS fetch failed: \(error)"
        case .pullFailed(let error):
            return "Git LFS pull failed: \(error)"
        }
    }
}

public struct GitRepositoryError: Error, CustomStringConvertible, DiagnosticLocationProviding {
    public let path: AbsolutePath
    public let message: String
    package let result: AsyncProcessResult

    public struct Location: DiagnosticLocation {
        public let path: AbsolutePath
        public var description: String {
            self.path.pathString
        }
    }

    public var diagnosticLocation: DiagnosticLocation? {
        Location(path: self.path)
    }

    public var description: String {
        let output = self.result.combinedOutput.spm_chomp().spm_multilineIndent(count: 4)
        return "\(self.message):\n\(output)"
    }
}

public struct GitCloneError: Error, CustomStringConvertible, DiagnosticLocationProviding {
    public let repository: RepositorySpecifier
    public let message: String
    package let result: AsyncProcessResult

    public struct Location: DiagnosticLocation {
        public let repository: RepositorySpecifier
        public var description: String {
            self.repository.location.description
        }
    }

    public var diagnosticLocation: DiagnosticLocation? {
        Location(repository: self.repository)
    }

    public var description: String {
        let output = self.result.combinedOutput.spm_chomp().spm_multilineIndent(count: 4)
        return "\(self.message):\n\(output)"
    }
}

// MARK: - Object store corruption detection

/// Substrings `git` emits when an operation fails because the local object store is missing or has
/// corrupt/incomplete objects (e.g. cached object files were evicted from disk). These failures are
/// recoverable by purging the repository and re-fetching from its origin, so they are deliberately
/// distinct from "the revision does not exist" failures (which a re-fetch cannot fix). Matched
/// case-insensitively. `git`'s plumbing object errors are not localized.
private let gitObjectStoreCorruptionMarkers: [String] = [
    "unable to read tree",        // "unable to read tree (<oid>)"
    "not a tree object",
    "not a valid object name",    // "Not a valid object name <oid>" (object missing from store)
    "bad object",                 // includes dangling "bad object refs/remotes/origin/<branch>"
    "is corrupt",                 // "loose object <oid> is corrupt"
    "object file",                // "object file ... is empty"
    "missing blob object",
    "missing tree object",
    "missing commit object",
]

/// Returns whether `output` indicates the local object store is missing or corrupt, such that
/// purging the repository and re-fetching from origin may recover.
func gitOutputIndicatesObjectStoreCorruption(_ output: String) -> Bool {
    let lowercased = output.lowercased()
    return gitObjectStoreCorruptionMarkers.contains { lowercased.contains($0) }
}

/// Returns whether `error` indicates the local git object store is missing or corrupt, in which
/// case purging the repository and re-fetching from its origin may recover.
///
/// Matches the error's full textual description (like `isOffline`) rather than switching on concrete
/// git error types: by the time a read failure reaches a recovery seam it has usually been wrapped by
/// a higher layer (e.g. manifest loading or tools-version parsing), but the underlying `git` message
/// is preserved in the description chain. See `gitObjectStoreCorruptionMarkers`.
func isGitObjectStoreCorruptionError(_ error: Error) -> Bool {
    gitOutputIndicatesObjectStoreCorruption("\(error)")
}

public enum GitProgressParser: FetchProgress {
    case enumeratingObjects(currentObjects: Int)
    case countingObjects(progress: Double, currentObjects: Int, totalObjects: Int)
    case compressingObjects(progress: Double, currentObjects: Int, totalObjects: Int)
    case receivingObjects(
        progress: Double,
        currentObjects: Int,
        totalObjects: Int,
        downloadProgress: String?,
        downloadSpeed: String?
    )
    case resolvingDeltas(progress: Double, currentObjects: Int, totalObjects: Int)

    /// The pattern used to match git output. Capture groups are labeled from ?<i0> to ?<i19>.
    static let pattern = #"""
    (?xi)
    (?:
        remote: \h+ (?<i0>Enumerating \h objects): \h+ (?<i1>[0-9]+)
    )|
    (?:
        remote: \h+ (?<i2>Counting \h objects): \h+ (?<i3>[0-9]+)% \h+ \((?<i4>[0-9]+)\/(?<i5>[0-9]+)\)
    )|
    (?:
        remote: \h+ (?<i6>Compressing \h objects): \h+ (?<i7>[0-9]+)% \h+ \((?<i8>[0-9]+)\/(?<i9>[0-9]+)\)
    )|
    (?:
        (?<i10>Resolving \h deltas): \h+ (?<i11>[0-9]+)% \h+ \((?<i12>[0-9]+)\/(?<i13>[0-9]+)\)
    )|
    (?:
        (?<i14>Receiving \h objects): \h+ (?<i15>[0-9]+)% \h+ \((?<i16>[0-9]+)\/(?<i17>[0-9]+)\)
        (?:, \h+ (?<i18>[0-9]+.?[0-9]+ \h [A-Z]iB) \h+ \| \h+ (?<i19>[0-9]+.?[0-9]+ \h [A-Z]iB\/s))?
    )
    """#
    static let regex = try? RegEx(pattern: pattern)

    init?(from string: String) {
        guard let matches = GitProgressParser.regex?.matchGroups(in: string).first,
              matches.count == 20 else { return nil }

        if matches[0] == "Enumerating objects" {
            guard let currentObjects = Int(matches[1]) else { return nil }

            self = .enumeratingObjects(currentObjects: currentObjects)
        } else if matches[2] == "Counting objects" {
            guard let progress = Double(matches[3]),
                  let currentObjects = Int(matches[4]),
                  let totalObjects = Int(matches[5]) else { return nil }

            self = .countingObjects(
                progress: progress / 100,
                currentObjects: currentObjects,
                totalObjects: totalObjects
            )

        } else if matches[6] == "Compressing objects" {
            guard let progress = Double(matches[7]),
                  let currentObjects = Int(matches[8]),
                  let totalObjects = Int(matches[9]) else { return nil }

            self = .compressingObjects(
                progress: progress / 100,
                currentObjects: currentObjects,
                totalObjects: totalObjects
            )

        } else if matches[10] == "Resolving deltas" {
            guard let progress = Double(matches[11]),
                  let currentObjects = Int(matches[12]),
                  let totalObjects = Int(matches[13]) else { return nil }

            self = .resolvingDeltas(
                progress: progress / 100,
                currentObjects: currentObjects,
                totalObjects: totalObjects
            )

        } else if matches[14] == "Receiving objects" {
            guard let progress = Double(matches[15]),
                  let currentObjects = Int(matches[16]),
                  let totalObjects = Int(matches[17]) else { return nil }

            let downloadProgress = matches[18]
            let downloadSpeed = matches[19]

            self = .receivingObjects(
                progress: progress / 100,
                currentObjects: currentObjects,
                totalObjects: totalObjects,
                downloadProgress: downloadProgress,
                downloadSpeed: downloadSpeed
            )

        } else {
            return nil
        }
    }

    public var message: String {
        switch self {
        case .enumeratingObjects: return "Enumerating objects"
        case .countingObjects: return "Counting objects"
        case .compressingObjects: return "Compressing objects"
        case .receivingObjects: return "Receiving objects"
        case .resolvingDeltas: return "Resolving deltas"
        }
    }

    public var step: Int {
        switch self {
        case .enumeratingObjects(let currentObjects):
            return currentObjects
        case .countingObjects(_, let currentObjects, _):
            return currentObjects
        case .compressingObjects(_, let currentObjects, _):
            return currentObjects
        case .receivingObjects(_, let currentObjects, _, _, _):
            return currentObjects
        case .resolvingDeltas(_, let currentObjects, _):
            return currentObjects
        }
    }

    public var totalSteps: Int? {
        switch self {
        case .enumeratingObjects:
            return 0
        case .countingObjects(_, _, let totalObjects):
            return totalObjects
        case .compressingObjects(_, _, let totalObjects):
            return totalObjects
        case .receivingObjects(_, _, let totalObjects, _, _):
            return totalObjects
        case .resolvingDeltas(_, _, let totalObjects):
            return totalObjects
        }
    }

    public var downloadProgress: String? {
        switch self {
        case .receivingObjects(_, _, _, let downloadProgress, _):
            return downloadProgress
        default:
            return nil
        }
    }

    public var downloadSpeed: String? {
        switch self {
        case .receivingObjects(_, _, _, _, let downloadSpeed):
            return downloadSpeed
        default:
            return nil
        }
    }
}

/// Processes stdout output and calls the progress callback with `GitStatus` objects.
private func gitFetchStatusFilter(_ bytes: [UInt8], progress: FetchProgress.Handler) {
    guard let string = String(bytes: bytes, encoding: .utf8) else { return }
    let lines = string
        .split { $0.isNewline }
        .map { String($0) }

    for line in lines {
        if let status = GitProgressParser(from: line) {
            switch status {
            case .receivingObjects:
                progress(status)
            default:
                continue
            }
        }
    }
}

extension RepositorySpecifier.Location {
    fileprivate var gitURL: String {
        switch self {
        case .path(let path):
            return path.pathString
        case .url(let url):
            return url.absoluteString
        }
    }
}
