//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2022-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//
import Foundation

import Basics
import _InternalTestSupport
@testable import SourceControl
import Testing
import enum TSCUtility.Git

struct GitRepositoryProviderTests {
    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func isValidDirectory() throws {
        try testWithTemporaryDirectory { sandbox in
            let provider = GitRepositoryProvider()

            // standard repository
            let repositoryPath = sandbox.appending("test")
            try localFileSystem.createDirectory(repositoryPath)
            initGitRepo(repositoryPath)
            #expect(try provider.isValidDirectory(repositoryPath))

            // no-checkout bare repository
            let noCheckoutRepositoryPath = sandbox.appending("test-no-checkout")
            try localFileSystem.copy(from: repositoryPath.appending(".git"), to: noCheckoutRepositoryPath)
            #expect(try provider.isValidDirectory(noCheckoutRepositoryPath))

            // non-git directory
            let notGitPath = sandbox.appending("test-not-git")
            #expect(throws: (any Error).self) {
                try provider.isValidDirectory(notGitPath)
            }

            // non-git child directory of a git directory
            let notGitChildPath = repositoryPath.appending("test-not-git")
            #expect(throws: (any Error).self) {
                try provider.isValidDirectory(notGitChildPath)
            }
        }
    }

    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func isValidDirectoryAcceptsLinkedWorktreeAndRejectsSubdirectories() async throws {
        try await testWithTemporaryDirectory { sandbox in
            let provider = GitRepositoryProvider()

            let repositoryPath = sandbox.appending("repo")
            try localFileSystem.createDirectory(repositoryPath.appending("sub"), recursive: true)
            try localFileSystem.writeFileContents(repositoryPath.appending(components: "sub", "file.txt"), string: "hello")
            initGitRepo(repositoryPath)

            let worktreePath = sandbox.appending("worktree")
            try await AsyncProcess.checkNonZeroExit(
                args: Git.tool, "-C", repositoryPath.pathString, "worktree", "add", "-b", "wt-branch", worktreePath.pathString
            )

            #expect(try provider.isValidDirectory(worktreePath))
            #expect(try !provider.isValidDirectory(worktreePath.appending("sub")))
            #expect(try !provider.isValidDirectory(repositoryPath.appending("sub")))
            #expect(try !provider.isValidDirectory(repositoryPath.appending(components: ".git", "objects")))

            #if !os(Windows)
            let symlinkPath = sandbox.appending("worktree-link")
            try localFileSystem.createSymbolicLink(symlinkPath, pointingAt: worktreePath, relative: false)
            #expect(try provider.isValidDirectory(symlinkPath))
            #endif
        }
    }

    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func isValidDirectoryAcceptsSubmoduleAndRejectsSubdirectory() async throws {
        try await testWithTemporaryDirectory { sandbox in
            let provider = GitRepositoryProvider()

            let childPath = sandbox.appending("child")
            try localFileSystem.createDirectory(childPath.appending("nested"), recursive: true)
            try localFileSystem.writeFileContents(childPath.appending(components: "nested", "file.txt"), string: "sub")
            initGitRepo(childPath)

            let parentPath = sandbox.appending("parent")
            try localFileSystem.createDirectory(parentPath)
            initGitRepo(parentPath)
            try await AsyncProcess.checkNonZeroExit(
                args: Git.tool, "-C", parentPath.pathString, "-c", "protocol.file.allow=always",
                "submodule", "add", childPath.pathString, "mysub"
            )

            let submodulePath = parentPath.appending("mysub")
            #expect(try provider.isValidDirectory(submodulePath))
            #expect(try !provider.isValidDirectory(submodulePath.appending("nested")))
        }
    }

    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func isValidDirectoryThrowsPrintableError() throws {
        try testWithTemporaryDirectory { temp in
            let provider = GitRepositoryProvider()
            let expectedErrorMessage = "not a git repository"
            #expect {
                try provider.isValidDirectory(temp)
            } throws: { error in
                let errorString = String(describing: error)
                let matched = errorString.contains(expectedErrorMessage)
                return matched
            }
        }
    }

    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func gitShellErrorIsPrintable() throws {
        let stdOut = "An error from Git - stdout"
        let stdErr = "An error from Git - stderr"
        let arguments = ["git", "error"]
        let command = "git error"
        let result = AsyncProcessResult(
            arguments: arguments,
            environment: [:],
            exitStatus: .terminated(code: 1),
            output: .success(Array(stdOut.utf8)),
            stderrOutput: .success(Array(stdErr.utf8))
        )
        let error = GitShellError(result: result)
        let errorString = "\(error)"
        #expect(
            errorString.contains(stdOut),
            "Error string '\(errorString)' should contain '\(stdOut)'")
        #expect(
            errorString.contains(stdErr),
            "Error string '\(errorString)' should contain '\(stdErr)'")
        #expect(
            errorString.contains(command),
            "Error string '\(errorString)' should contain '\(command)'")
    }

    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func gitShellErrorEmptyStdOut() throws {
        let stdErr = "An error from Git - stderr"
        let result = AsyncProcessResult(
            arguments: ["git", "error"],
            environment: [:],
            exitStatus: .terminated(code: 1),
            output: .success([]),
            stderrOutput: .success(Array(stdErr.utf8))
        )
        let error = GitShellError(result: result)
        let errorString = "\(error)"
        #expect(
            errorString.contains(stdErr),
            "Error string '\(errorString)' should contain '\(stdErr)'")
    }

    @Test(
        .bug("https://github.com/swiftlang/swift-package-manager/issues/8564"),
        .disabled(if: CiEnvironment.runningInSelfHostedPipeline && ProcessInfo.hostOperatingSystem == .windows),
    )
    func gitShellErrorEmptyStdErr() throws {
        let stdOut = "An error from Git - stdout"
        let result = AsyncProcessResult(
            arguments: ["git", "error"],
            environment: [:],
            exitStatus: .terminated(code: 1),
            output: .success(Array(stdOut.utf8)),
            stderrOutput: .success([])
        )
        let error = GitShellError(result: result)
        let errorString = "\(error)"
        #expect(
            errorString.contains(stdOut),
            "Error string '\(errorString)' should contain '\(stdOut)'"
        )
    }
}

struct GitNetworkTimeoutOverridesTests {
    @Test
    func defaultsAreInjectedWhenEnvironmentIsEmpty() {
        let overrides = gitNetworkTimeoutOverrides(environment: [:])
        #expect(overrides == [
            "-c", "http.lowSpeedLimit=\(GitNetworkTimeoutDefaults.lowSpeedLimitBytesPerSecond)",
            "-c", "http.lowSpeedTime=\(GitNetworkTimeoutDefaults.lowSpeedTimeSeconds)",
        ])
    }

    @Test(arguments: ["1", "true", "TRUE", "yes", "Yes", "on", "ON"])
    func disableFlagSuppressesOverrides(value: String) {
        let overrides = gitNetworkTimeoutOverrides(environment: [
            EnvironmentKey(ConfigurableEnvVar.SWIFTPM_GIT_LOW_SPEED_TIMEOUTS_DISABLED.rawValue): value,
        ])
        #expect(overrides == [])
    }

    @Test(arguments: ["", "0", "false", "no", "off", "anything-else"])
    func nonTruthyDisableFlagDoesNotSuppressOverrides(value: String) {
        let overrides = gitNetworkTimeoutOverrides(environment: [
            EnvironmentKey(ConfigurableEnvVar.SWIFTPM_GIT_LOW_SPEED_TIMEOUTS_DISABLED.rawValue): value,
        ])
        #expect(!overrides.isEmpty)
    }
}
