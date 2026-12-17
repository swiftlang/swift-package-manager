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

import XCTest

import Basics
@testable import PackageModel

final class PackageIdentityParserTests: XCTestCase {
    func testPackageIdentityDescriptions() {
        XCTAssertEqual(PackageIdentityParser("foo").description, "foo")
        XCTAssertEqual(PackageIdentityParser("/foo").description, "foo")
        XCTAssertEqual(PackageIdentityParser("/foo/bar").description, "bar")
        XCTAssertEqual(PackageIdentityParser("foo/bar").description, "bar")
        XCTAssertEqual(PackageIdentityParser("https://foo/bar/baz").description, "baz")
        XCTAssertEqual(PackageIdentityParser("git@github.com/foo/bar/baz").description, "baz")
        XCTAssertEqual(PackageIdentityParser("/path/to/foo/bar/baz/").description, "baz")
        XCTAssertEqual(PackageIdentityParser("https://foo/bar/baz.git").description, "baz")
        XCTAssertEqual(PackageIdentityParser("git@github.com/foo/bar/baz.git").description, "baz")
        XCTAssertEqual(PackageIdentityParser("/path/to/foo/bar/baz.git").description, "baz")
    }

    #if os(Windows)
    func testWindowsDriveRoot() throws {
        XCTAssertEqual(PackageIdentityParser(#"X:\"#).description, "x")
        XCTAssertEqual(PackageIdentityParser("X:/").description, "x")
        XCTAssertEqual(PackageIdentityParser(#"X:\foo"#).description, "foo")

        // The identity is used to name files, so it must not be able to redirect a path to another drive.
        let directory = try AbsolutePath(validating: #"C:\tmp"#)
        let identity = try PackageIdentity(path: AbsolutePath(validating: #"X:\"#))
        XCTAssertEqual(directory.appending("\(identity)-manifest.exe").parentDirectory, directory)
    }
    #endif
}
