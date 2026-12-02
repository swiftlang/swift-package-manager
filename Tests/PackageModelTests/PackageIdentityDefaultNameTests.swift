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

import Basics
import XCTest

@testable import PackageModel

final class PackageIdentityDefaultNameTests: XCTestCase {
    func testDefaultNameFromLocation() {
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "foo"), "foo")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "/foo"), "foo")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "/foo/bar"), "bar")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "foo/bar"), "bar")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "https://foo/bar/baz"), "baz")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "git@github.com/foo/bar/baz"), "baz")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "/path/to/foo/bar/baz/"), "baz")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "https://foo/bar/baz.git"), "baz")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "git@github.com/foo/bar/baz.git"), "baz")
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "/path/to/foo/bar/baz.git"), "baz")
    }

    func testDefaultNamePreservesCase() {
        XCTAssertEqual(PackageIdentity.defaultName(fromLocation: "https://example.com/Mona/LinkedList.git"), "LinkedList")
    }

    func testIdentityNameCasing() {
        // URL and path derived identities are lowercased, as the legacy identity was.
        XCTAssertEqual(PackageIdentity(remoteSourceControl: SourceControlURL("https://example.com/Mona/LinkedList.git")).name, "linkedlist")
        // Plain names keep their original casing...
        XCTAssertEqual(PackageIdentity.plain("LinkedList").name, "LinkedList")
        XCTAssertEqual(PackageIdentity.plain("LinkedList").description, "LinkedList")
        // ...but equality and hashing are case-insensitive.
        XCTAssertEqual(PackageIdentity.plain("LinkedList"), PackageIdentity.plain("linkedlist"))
        XCTAssertEqual(PackageIdentity.plain("LinkedList").hashValue, PackageIdentity.plain("linkedlist").hashValue)
        XCTAssertEqual(
            PackageIdentity.plain("LinkedList"),
            PackageIdentity(remoteSourceControl: SourceControlURL("https://example.com/Mona/LinkedList.git"))
        )
    }
}
