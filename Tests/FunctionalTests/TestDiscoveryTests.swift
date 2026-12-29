//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2017 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Basics
import PackageModel
import SPMBuildCore
import _InternalTestSupport
import Testing
import struct Foundation.UUID
import class Foundation.ProcessInfo

@Suite(
    .serializedIfOnWindows,
    .tags(
        .Feature.TestDiscovery,
    ),
)
struct TestDiscoveryTests {

    @Test(
        .issue("https://github.com/swiftlang/swift-package-manager/issues/8623", relationship: .verifies),
        .enabled(if: [.macOS, .linux].contains(ProcessInfo.hostOperatingSystem)),
    )
    func testObservationHasExplicitSendability() async throws {
        try await fixture(name: "Miscellaneous/TestDiscovery/hello world") { fixturePath in
            let (stdout, stderr) = try await executeSwiftTest(
                fixturePath,
                extraArgs: ["--test-output", "experimentalSummary"],
                Xswiftc: ["-Xfrontend", "-require-explicit-sendable", "-warnings-as-errors"],
                buildSystem: .native,
                throwIfCommandFails: true
            )
            let diagnostics = stdout + stderr
            #expect(!diagnostics.contains("public class 'SwiftPMXCTestObserver' does not specify"))
            #expect(!diagnostics.contains("public class 'FileLock' does not specify"))
            #expect(stdout.contains("Executed 1 test"))
        }
    }

    @Test(
        .tags(
            .Feature.Command.Build,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func build(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue("Windows builds encounter long path handling issues", isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Simple") { fixturePath in
                let (stdout, _) = try await executeSwiftBuild(fixturePath, buildSystem: buildSystem)
                // in "swift build" build output goes to stdout
                #expect(stdout.contains("Build complete!"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows
        }
    }

    @Test(
        .tags(
            .Feature.Command.Test,
            .Feature.CommandLineArguments.VeryVerbose,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func discovery(_ buildSystem: BuildSystemProvider.Kind) async throws {
            try await fixture(name: "Miscellaneous/TestDiscovery/Simple") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, extraArgs: ["-vv"], buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                #expect(stdout.contains("Executed 3 tests"))
            }
    }

    @Test(
        .tags(
            .Feature.Command.Test,
            .Feature.SpecialCharacters,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        .IssueWindowsCannotSaveAttachment,
        .issue("https://github.com/swiftlang/swift-build/issues/333", relationship: .defect),
        .bug("https://github.com/swiftlang/swift-build/issues/13"),
        // arguments: [BuildSystemProvider.Kind.native],
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func nonStandardName(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue(isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/hello world") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                #expect(stdout.contains("Executed 1 test"))
            }
        } when: {
            buildSystem == .swiftbuild && [.windows, .macOS].contains(ProcessInfo.hostOperatingSystem)
        }
    }

    @Test(
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func asyncMethods(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue("Windows builds encounter long path handling issues", isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Async") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                #expect(stdout.contains("Executed 4 tests"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows
        }
    }

    // FIXME: eliminate extraneous warnings with --build-system swiftbuild
    @Test(
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        .IssueWindowsCannotSaveAttachment,
        .issue("https://github.com/swiftlang/swift-build/issues/573", relationship: .defect),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func discovery_whenNoTests(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue(
            "https://github.com/swiftlang/swift-build/issues/573",
            isIntermittent: true,
        ) {
            try await fixture(name: "Miscellaneous/TestDiscovery/NoTests") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // we are expecting that no warning is produced
                let filteredStderr = filterSwiftPMOutput(content: stderr)
                #expect(!filteredStderr.contains("warning:")) // this needs to be updated with the exact warning we do not expect.
                // in "swift test" test output goes to stdout
                #expect(stdout.contains("Executed 0 tests"))
            }
        } when: {
            (buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows)
            || (buildSystem == .native && ProcessInfo.hostOperatingSystem == .windows)
        }
    }

    // FIXME: --build-system swiftbuild should support hand-authored entry points.
    @Test(
        .bug("https://github.com/swiftlang/swift-build/issues/572"),
        .IssueWindowsCannotSaveAttachment,
        .skipHostOS(.macOS),
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms, SwiftModule.testEntryPointNames
    )
    func entryPointOverride(
        _ buildSystem: BuildSystemProvider.Kind,
        testEntrypointName: String
    ) async throws {
        try await withKnownIssue(isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Simple") { fixturePath in
                let random = UUID().uuidString
                let manifestPath = fixturePath.appending(components: "Tests", testEntrypointName)
                try localFileSystem.writeFileContents(manifestPath, string: "print(\"\(random)\")")
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                #expect(!stdout.contains("Executed 1 test"))
                #expect(stdout.contains(random), "stderr: \(stderr)")
            }
        } when: {
            [.windows, .linux, .freebsd].contains(ProcessInfo.hostOperatingSystem) && buildSystem == .swiftbuild
        }
    }

    @Test(
        .skipHostOS(.macOS),
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func entryPointOverrideIgnored(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue("Windows builds encounter long path handling issues", isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Simple") { fixturePath in
                let manifestPath = fixturePath.appending(components: "Tests", SwiftModule.defaultTestEntryPointName)
                try localFileSystem.writeFileContents(manifestPath, string: "fatalError(\"should not be called\")")
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, extraArgs: ["--enable-test-discovery"], buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                #expect(!stdout.contains("Executed 1 test"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows
        }
    }

    @Test(
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testExtensions(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue("Windows builds encounter long path handling issues", isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Extensions") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                let delimiter: String
                #if os(macOS)
                delimiter = " "
                #else
                delimiter = "."
                #endif
                #expect(stdout.contains("SimpleTests1\(delimiter)testExample1"))
                #expect(stdout.contains("SimpleTests1\(delimiter)testExample1_a"))
                #expect(stdout.contains("SimpleTests2\(delimiter)testExample2"))
                #expect(stdout.contains("SimpleTests2\(delimiter)testExample2_a"))
                #expect(stdout.contains("SimpleTests4\(delimiter)testExample"))
                #expect(stdout.contains("SimpleTests4\(delimiter)testExample1"))
                #expect(stdout.contains("SimpleTests4\(delimiter)testExample2"))
                #expect(stdout.contains("Executed 7 tests"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows
        }
    }

    @Test(
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func deprecatedTests(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue("Windows builds encounter long path handling issues", isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Deprecation") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" test output goes to stdout
                let buidlSystemDeprecationDiag = Basics.Diagnostic.deprecatedBuildSystem(buildSystem: buildSystem)
                let filteredStderr = stderr.components(separatedBy: "\n").filter { !$0.contains(buidlSystemDeprecationDiag.message)}.joined(separator: "\n")
                #expect(stdout.contains("Executed 2 tests"))
                #expect(!filteredStderr.contains("is deprecated"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows
        }
    }

    @Test(
        .tags(
            .Feature.Command.Test,
        ),
        .tags(
            .Feature.CommandLineArguments.BuildSystem,
        ),
        arguments: SupportedBuildSystemOnAllPlatforms,
    )
    func testSubclassedTestClassTests(_ buildSystem: BuildSystemProvider.Kind) async throws {
        try await withKnownIssue("Windows builds encounter long path handling issues", isIntermittent: true) {
            try await fixture(name: "Miscellaneous/TestDiscovery/Subclass") { fixturePath in
                let (stdout, stderr) = try await executeSwiftTest(fixturePath, buildSystem: buildSystem)
                // in "swift test" build output goes to stderr
                #expect(stderr.contains("Build complete!"))
                // in "swift test" test output goes to stdout
                let delimiter: String
                #if os(macOS)
                delimiter = " "
                #else
                delimiter = "."
                #endif
                #expect(stdout.contains("Tests3\(delimiter)test11"))
                #expect(stdout.contains("->Module1::Tests1::test11"))
                #expect(stdout.contains("Tests3\(delimiter)test12"))
                #expect(stdout.contains("->Module1::Tests1::test12"))
                #expect(stdout.contains("Tests3\(delimiter)test13"))
                #expect(stdout.contains("->Module1::Tests1::test13"))
                #expect(stdout.contains("Tests3\(delimiter)test21"))
                #expect(stdout.contains("->Module1::Tests2::test21"))
                #expect(stdout.contains("Tests3\(delimiter)test22"))
                #expect(stdout.contains("->Module1::Tests2::test22"))
                #expect(stdout.contains("Tests3\(delimiter)test31"))
                #expect(stdout.contains("->Module1::Tests3::test31"))
                #expect(stdout.contains("Tests3\(delimiter)test32"))
                #expect(stdout.contains("->Module1::Tests3::test32"))
                #expect(stdout.contains("Tests3\(delimiter)test33"))
                #expect(stdout.contains("->Module1::Tests3::test33"))

                #expect(stdout.contains("->Module2::Tests1::test11"))
                #expect(stdout.contains("->Module2::Tests1::test12"))
            }
        } when: {
            buildSystem == .swiftbuild && ProcessInfo.hostOperatingSystem == .windows
        }
    }
}
