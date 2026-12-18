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
@testable import PackageModel
import Testing

import struct TSCBasic.AbsolutePath
import struct TSCBasic.ByteString
import enum TSCBasic.FileMode
import struct TSCBasic.FileSystemError

struct DependencyMapperTests {
    private let parentPath = try! Basics.AbsolutePath(validating: "/parent")

    private func mappedFileSystemPath(
        _ path: String,
        fileSystem: FileSystem
    ) throws -> Basics.AbsolutePath {
        let mapper = DefaultDependencyMapper(identityResolver: DefaultIdentityResolver())
        let dependency = MappablePackageDependency(
            parentPackagePath: parentPath,
            kind: .fileSystem(name: nil, path: path),
            productFilter: .everything,
            traits: nil
        )
        let mapped = try mapper.mappedDependency(dependency, fileSystem: fileSystem)
        guard case .fileSystem(let settings) = mapped else {
            Issue.record("expected fileSystem-kind dependency, got \(mapped)")
            throw FileSystemError(.unsupported)
        }
        return settings.path
    }

    @Test
    func tildePathIsExpandedAgainstHomeDirectory() throws {
        // InMemoryFileSystem provides a synthetic home at /home/user — the
        // happy path that should keep working after the regression fix.
        let resolved = try mappedFileSystemPath("~/Library/Stuff", fileSystem: InMemoryFileSystem())
        #expect(resolved == (try Basics.AbsolutePath(validating: "/home/user/Library/Stuff")))
    }

    @Test
    func tildePathThrowsInsteadOfCrashingWhenHomeDirectoryUnsupported() {
        // Regression test for rdar://177668882: a remote source-control
        // package whose manifest contains `.package(path: "~/...")` previously
        // crashed Xcode because the underlying GitFileSystemView's
        // `homeDirectory` aborted with `fatalError` instead of throwing. Make
        // sure the dependency mapper now produces an actionable error.
        #expect {
            try mappedFileSystemPath(
                "~/Documents/games/BoardGameKitHost",
                fileSystem: ThrowingHomeDirectoryFileSystem()
            )
        } throws: { error in
            let description = String(describing: error)
            return description.contains("~/") && description.contains("BoardGameKitHost")
        }
    }

    @Test
    func absolutePathIsLeftAlone() throws {
        let resolved = try mappedFileSystemPath("/absolute/path", fileSystem: InMemoryFileSystem())
        #expect(resolved == (try Basics.AbsolutePath(validating: "/absolute/path")))
    }

    @Test
    func relativePathIsResolvedAgainstParent() throws {
        let resolved = try mappedFileSystemPath("Sibling", fileSystem: InMemoryFileSystem())
        #expect(resolved == parentPath.appending(component: "Sibling"))
    }

    private func sourceControlDependency(
        url: String,
        name: String? = nil,
        mirrors: [String: String] = [:]
    ) throws -> PackageDependency {
        let mapper = DefaultDependencyMapper(identityResolver: DefaultIdentityResolver(locationMapper: { mirrors[$0] ?? $0 }))
        let dependency = MappablePackageDependency(
            parentPackagePath: parentPath,
            kind: .sourceControl(name: name, location: url, requirement: .exact("1.0.0")),
            productFilter: .everything,
            traits: nil
        )
        return try mapper.mappedDependency(dependency, fileSystem: InMemoryFileSystem())
    }

    @Test
    func mirroredPackageNamesMapsRenamedDependencyToItsMirrorIdentity() throws {
        let url = "https://scm.com/org/foo"
        let names = PackageDependency.mirroredPackageNames(
            declared: [try sourceControlDependency(url: url)],
            mapped: [try sourceControlDependency(url: url, mirrors: [url: "https://scm.com/mirror/Foo-Mirror"])]
        )
        #expect(names == ["foo": "foo-mirror"])
    }

    @Test
    func mirroredPackageNamesMapsRegistryMirrorToItsIdentity() throws {
        let url = "https://scm.com/org/foo"
        let names = PackageDependency.mirroredPackageNames(
            declared: [try sourceControlDependency(url: url)],
            mapped: [try sourceControlDependency(url: url, mirrors: [url: "org.foo"])]
        )
        #expect(names == ["foo": "org.foo"])
    }

    @Test
    func mirroredPackageNamesIsEmptyWithoutMirrors() throws {
        let dependency = try sourceControlDependency(url: "https://scm.com/org/foo")
        #expect(PackageDependency.mirroredPackageNames(declared: [dependency], mapped: [dependency]).isEmpty)
    }

    @Test
    func mirroredPackageNamesKeepsExplicitNameAcrossSourceControlMirror() throws {
        let url = "https://scm.com/org/foo"
        let names = PackageDependency.mirroredPackageNames(
            declared: [try sourceControlDependency(url: url, name: "Foo")],
            mapped: [try sourceControlDependency(url: url, name: "Foo", mirrors: [url: "https://scm.com/mirror/foo-mirror"])]
        )
        #expect(names.isEmpty)
    }

    @Test
    func mirroredPackageNamesKeepsFirstOfDependenciesSharingAName() throws {
        let first = "https://scm.com/a/foo"
        let second = "https://scm.com/b/foo"
        let mirrors = [first: "https://scm.com/mirror/foo-a", second: "https://scm.com/mirror/foo-b"]
        let names = PackageDependency.mirroredPackageNames(
            declared: [try sourceControlDependency(url: first), try sourceControlDependency(url: second)],
            mapped: [
                try sourceControlDependency(url: first, mirrors: mirrors),
                try sourceControlDependency(url: second, mirrors: mirrors),
            ]
        )
        #expect(names == ["foo": "foo-a"])
    }

    @Test
    func identityResolverConformanceDoesNotNeedMappedIdentity() throws {
        struct LocationOnlyResolver: IdentityResolver {
            let base = DefaultIdentityResolver(locationMapper: { $0 == "https://scm.com/org/foo" ? "https://scm.com/mirror/foo-mirror" : $0 })

            func resolveIdentity(for packageKind: PackageReference.Kind) throws -> PackageIdentity {
                try base.resolveIdentity(for: packageKind)
            }

            func resolveIdentity(for url: SourceControlURL) throws -> PackageIdentity {
                try base.resolveIdentity(for: url)
            }

            func resolveIdentity(for path: Basics.AbsolutePath) throws -> PackageIdentity {
                try base.resolveIdentity(for: path)
            }

            func mappedLocation(for location: String) -> String {
                base.mappedLocation(for: location)
            }
        }

        let mapper = DefaultDependencyMapper(identityResolver: LocationOnlyResolver())
        let dependency = MappablePackageDependency(
            parentPackagePath: parentPath,
            kind: .sourceControl(name: nil, location: "https://scm.com/org/foo", requirement: .exact("1.0.0")),
            productFilter: .everything,
            traits: nil
        )
        let mapped = try mapper.mappedDependency(dependency, fileSystem: InMemoryFileSystem())
        #expect(mapped.identity == .plain("foo-mirror"))
    }
}

// MARK: - Test FileSystem stub

/// A minimal `FileSystem` whose only meaningful behavior is that
/// `homeDirectory` throws `FileSystemError(.unsupported)`. Mirrors the surface
/// area that production `GitFileSystemView` exposes for `~/` expansion. Every
/// other method traps so that any unexpected access during the test fails
/// loudly rather than silently returning bogus data.
private final class ThrowingHomeDirectoryFileSystem: FileSystem {
    var homeDirectory: TSCBasic.AbsolutePath {
        get throws { throw FileSystemError(.unsupported) }
    }

    var cachesDirectory: TSCBasic.AbsolutePath? { nil }

    var tempDirectory: TSCBasic.AbsolutePath {
        get throws { throw FileSystemError(.unsupported) }
    }

    var currentWorkingDirectory: TSCBasic.AbsolutePath? { nil }

    func exists(_ path: TSCBasic.AbsolutePath, followSymlink: Bool) -> Bool { unreachable() }
    func isDirectory(_ path: TSCBasic.AbsolutePath) -> Bool { unreachable() }
    func isFile(_ path: TSCBasic.AbsolutePath) -> Bool { unreachable() }
    func isExecutableFile(_ path: TSCBasic.AbsolutePath) -> Bool { unreachable() }
    func isSymlink(_ path: TSCBasic.AbsolutePath) -> Bool { unreachable() }
    func isReadable(_ path: TSCBasic.AbsolutePath) -> Bool { unreachable() }
    func isWritable(_ path: TSCBasic.AbsolutePath) -> Bool { unreachable() }
    func getDirectoryContents(_ path: TSCBasic.AbsolutePath) throws -> [String] { try unreachableThrowing() }
    func changeCurrentWorkingDirectory(to path: TSCBasic.AbsolutePath) throws { try unreachableThrowing() }
    func createDirectory(_ path: TSCBasic.AbsolutePath, recursive: Bool) throws { try unreachableThrowing() }
    func createSymbolicLink(_ path: TSCBasic.AbsolutePath, pointingAt destination: TSCBasic.AbsolutePath, relative: Bool) throws { try unreachableThrowing() }
    func readFileContents(_ path: TSCBasic.AbsolutePath) throws -> ByteString { try unreachableThrowing() }
    func writeFileContents(_ path: TSCBasic.AbsolutePath, bytes: ByteString) throws { try unreachableThrowing() }
    func removeFileTree(_ path: TSCBasic.AbsolutePath) throws { try unreachableThrowing() }
    func chmod(_ mode: FileMode, path: TSCBasic.AbsolutePath, options: Set<FileMode.Option>) throws { try unreachableThrowing() }
    func copy(from sourcePath: TSCBasic.AbsolutePath, to destinationPath: TSCBasic.AbsolutePath) throws { try unreachableThrowing() }
    func move(from sourcePath: TSCBasic.AbsolutePath, to destinationPath: TSCBasic.AbsolutePath) throws { try unreachableThrowing() }

    private func unreachable(function: StaticString = #function) -> Bool {
        Issue.record("ThrowingHomeDirectoryFileSystem.\(function) was called unexpectedly")
        return false
    }

    private func unreachableThrowing(function: StaticString = #function) throws -> Never {
        Issue.record("ThrowingHomeDirectoryFileSystem.\(function) was called unexpectedly")
        throw FileSystemError(.unsupported)
    }
}
