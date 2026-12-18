//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2014-2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import Basics

import struct TSCBasic.StringError

extension GitRepository {
    /// Exports the contents of `HEAD` into `directory`, including the contents
    /// of any submodules at the commits recorded in their superprojects.
    ///
    /// `git archive` records submodules as empty directories, so each
    /// submodule is archived separately and extracted over the empty directory
    /// the superproject's archive left behind. Nested submodules are handled
    /// by walking the gitlinks in each repository's tree, which also finds
    /// submodules that have not been initialized; those are an error, since
    /// silently omitting their contents would produce an incomplete export.
    ///
    /// - Parameters:
    ///   - directory: The directory to export into. It is created if needed.
    ///   - archiver: The archiver used to extract the intermediate archives
    ///     produced by `git archive`.
    public func export(to directory: AbsolutePath, archiver: any Archiver) async throws {
        guard self.isWorkingRepo else {
            throw InternalError("This operation is only valid in a working repository")
        }

        try localFileSystem.createDirectory(directory, recursive: true)

        try await withTemporaryDirectory { temporaryDirectory in
            // Create the intermediate archives while holding the repository
            // lock, then extract them once it has been released.
            let archives = try self.lock.withLock {
                try self.createExportArchives(in: temporaryDirectory)
            }
            for archive in archives {
                let destination = archive.relativePath.map { directory.appending($0) } ?? directory
                try localFileSystem.createDirectory(destination, recursive: true)
                try await archiver.extract(from: archive.path, to: destination)
            }
        }
    }

    /// A `git archive` of one repository in the export, together with where
    /// its contents belong relative to the export directory (`nil` for the
    /// top-level repository).
    private struct ExportArchive {
        let path: AbsolutePath
        let relativePath: RelativePath?
    }

    /// A repository to archive as part of an export.
    private struct ExportEntry {
        let repository: GitRepository
        let relativePath: RelativePath?
        let revision: String
    }

    /// Discovers the submodules recorded in `HEAD`, recursively, and archives
    /// this repository and each submodule at its recorded commit.
    ///
    /// Must be called with `lock` held.
    private func createExportArchives(in temporaryDirectory: AbsolutePath) throws -> [ExportArchive] {
        var entries = [ExportEntry(repository: self, relativePath: nil, revision: "HEAD")]
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            index += 1
            for submodule in try entry.repository.submodules(at: entry.revision) {
                let relativePath = try entry.relativePath.map { $0.appending(submodule.path) } ?? submodule.path
                let submodulePath = self.path.appending(relativePath)
                guard localFileSystem.exists(submodulePath.appending(".git")) else {
                    throw StringError(
                        "Cannot export repository: the submodule at '\(relativePath.pathString)' has not been "
                            + "initialized. Run 'git submodule update --init --recursive' and try again."
                    )
                }
                entries.append(
                    ExportEntry(
                        repository: GitRepository(git: self.git, path: submodulePath),
                        relativePath: relativePath,
                        revision: submodule.revision
                    )
                )
            }
        }

        return try entries.enumerated().map { index, entry in
            let archivePath = temporaryDirectory.appending("export-\(index).zip")
            if entry.relativePath == nil {
                // The top-level repository, whose lock the caller already holds.
                try entry.repository.archive(revision: entry.revision, to: archivePath)
            } else {
                try entry.repository.lock.withLock {
                    try entry.repository.archive(revision: entry.revision, to: archivePath)
                }
            }
            return ExportArchive(path: archivePath, relativePath: entry.relativePath)
        }
    }

    /// The submodules recorded in the tree of `revision`, as paths relative
    /// to this repository and the commit recorded for each of them.
    private func submodules(at revision: String) throws -> [(path: RelativePath, revision: String)] {
        // Gitlinks (mode 160000) are how submodules are recorded in a tree.
        // Listing the tree rather than asking git about initialized
        // submodules finds uninitialized ones too, and recursing into each
        // submodule's recorded tree keeps nested paths relative to the
        // top-level repository. `-z` keeps paths with spaces or other special
        // characters unquoted.
        let listing = try self.callGit(
            "ls-tree",
            "-r",
            "-z",
            revision,
            failureMessage: "Couldn’t list repository submodules"
        )
        return try listing.split(separator: "\0").compactMap { entry in
            // Each entry is "<mode> <type> <object>\t<path>".
            guard let tab = entry.firstIndex(of: "\t") else {
                return nil
            }
            let fields = entry[..<tab].split(separator: " ")
            guard fields.count == 3, fields[0] == "160000", fields[1] == "commit" else {
                return nil
            }
            let revision = String(fields[2])
            // 40 characters for SHA-1 repositories, 64 for SHA-256.
            guard Hash(revision) != nil else {
                return nil
            }
            return (try RelativePath(validating: String(entry[entry.index(after: tab)...])), revision)
        }
    }

    /// Archives a single revision of this repository, without descending
    /// into its submodules.
    private func archive(revision: String, to path: AbsolutePath) throws {
        try self.callGit(
            "archive",
            "--format",
            "zip",
            "--output",
            path.pathString,
            revision,
            failureMessage: "Couldn’t create an archive"
        )
    }
}
