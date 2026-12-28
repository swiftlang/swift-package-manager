//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics
public import CoreCommands
import Foundation
import PackageModel
import Workspace

/// Manages directories for template testing operations.
public struct TemplateTestingDirectoryManager {
    let fileSystem: FileSystem
    let helper: TemporaryDirectoryHelper
    let observabilityScope: ObservabilityScope

    public init(fileSystem: FileSystem, observabilityScope: ObservabilityScope) {
        self.fileSystem = fileSystem
        self.helper = TemporaryDirectoryHelper(fileSystem: fileSystem)
        self.observabilityScope = observabilityScope
    }

    /// Creates temporary directories for testing operations.
    public func createTemporaryDirectories(directories: Set<String>) throws -> [Basics.AbsolutePath] {
        let tempDir = try helper.createTemporaryDirectory()
        return try self.helper.createSubdirectories(in: tempDir, names: Array(directories))
    }

    /// Creates the output directory for test results.
    public func createOutputDirectory(
        outputDirectoryPath: Basics.AbsolutePath,
        swiftCommandState: SwiftCommandState
    ) throws {
        let manifestPath = outputDirectoryPath.appending(component: Manifest.filename)
        let fs = swiftCommandState.fileSystem

        if !self.helper.directoryExists(outputDirectoryPath) {
            try fileSystem.createDirectory(outputDirectoryPath)
        } else if fs.exists(manifestPath) {
            self.observabilityScope.emit(
                error: DirectoryManagerError.foundManifestFile(path: outputDirectoryPath)
            )
            throw DirectoryManagerError.foundManifestFile(path: outputDirectoryPath)
        }
    }
}
