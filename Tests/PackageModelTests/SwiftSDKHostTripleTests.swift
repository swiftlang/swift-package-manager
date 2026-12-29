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

@testable import Basics
@_spi(SwiftPMInternal)
@testable import PackageModel
import XCTest

final class SwiftSDKHostTripleTests: XCTestCase {
    func testHostToolsetOptionsArePreservedForAnExplicitHostTriple() throws {
        let fileSystem = InMemoryFileSystem()
        let scope = ObservabilitySystem.NOOP
        let hostTriple = try Triple("x86_64-unknown-linux-gnu")
        let otherTriple = try Triple("aarch64-unknown-linux-gnu")
        let binDir = AbsolutePath.root.appending(components: "usr", "bin")
        let hostToolset = Toolset(
            knownTools: [
                .cCompiler: .init(path: binDir.appending("clang"), extraCLIOptions: ["-fPIC"]),
                .cxxCompiler: .init(path: binDir.appending("clang++"), extraCLIOptions: ["-fPIC"]),
                .swiftCompiler: .init(path: binDir.appending("swiftc"), extraCLIOptions: ["-g"]),
            ],
            rootPaths: [binDir]
        )
        let hostSDK = SwiftSDK(
            hostTriple: hostTriple,
            targetTriple: hostTriple,
            toolset: hostToolset,
            pathsConfiguration: .init()
        )
        let store = SwiftSDKBundleStore(
            swiftSDKsDirectory: .root,
            hostToolchainBinDir: binDir,
            fileSystem: fileSystem,
            observabilityScope: scope,
            outputHandler: { _ in }
        )

        func derive(triple: Triple? = nil, toolsets: [AbsolutePath] = []) throws -> SwiftSDK {
            try SwiftSDK.deriveTargetSwiftSDK(
                hostSwiftSDK: hostSDK,
                hostTriple: hostTriple,
                customToolsets: toolsets,
                customCompileTriple: triple,
                store: store,
                observabilityScope: scope,
                fileSystem: fileSystem
            )
        }

        let implicit = try derive()
        XCTAssertEqual(implicit.targetTriple, hostTriple)
        XCTAssertEqual(implicit.toolset, hostToolset)

        let explicit = try derive(triple: hostTriple)
        XCTAssertEqual(explicit.targetTriple, hostTriple)
        XCTAssertEqual(explicit.toolset, implicit.toolset)

        let crossCompiled = try derive(triple: otherTriple)
        XCTAssertEqual(crossCompiled.targetTriple, otherTriple)
        XCTAssertEqual(crossCompiled.toolset.rootPaths, hostToolset.rootPaths)
        for (tool, properties) in hostToolset.knownTools {
            XCTAssertEqual(crossCompiled.toolset.knownTools[tool]?.path, properties.path)
            XCTAssertEqual(crossCompiled.toolset.knownTools[tool]?.extraCLIOptions, [])
        }

        let toolsetPath = AbsolutePath.root.appending("toolset.json")
        try fileSystem.writeFileContents(toolsetPath, string: """
            {"schemaVersion":"1.0","cCompiler":{"extraCLIOptions":["-pedantic"]}}
            """)
        let custom = try derive(triple: otherTriple, toolsets: [toolsetPath])
        XCTAssertEqual(custom.targetTriple, otherTriple)
        XCTAssertEqual(custom.toolset.knownTools[.cCompiler]?.extraCLIOptions, ["-fPIC", "-pedantic"])
        XCTAssertEqual(custom.toolset.knownTools[.swiftCompiler]?.extraCLIOptions, ["-g"])
    }
}
