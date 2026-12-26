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

import PackageModel
import Testing

struct PackageIdentityTests {
    @Test(
        arguments: [
            ("LinkedList", "linkedlist"),
            ("stra\u{DF}e", "strasse"),
            ("STRA\u{1E9E}E", "strasse"),
            ("\u{FB01}le", "file"),
            ("\u{3C3}\u{3BF}\u{3C6}\u{3CC}\u{3C2}", "\u{3A3}\u{39F}\u{3A6}\u{38C}\u{3A3}"),
            ("caf\u{E9}", "CAFE\u{301}"),
            ("\u{1FB4}", "\u{1FB3}\u{301}"),
        ]
    )
    func equivalentIdentitiesAreEqual(_ lhs: String, _ rhs: String) {
        let lhs = PackageIdentity.plain(lhs)
        let rhs = PackageIdentity.plain(rhs)

        #expect(lhs == rhs)
        #expect(!(lhs < rhs))
        #expect(!(lhs > rhs))
        #expect(lhs.hashValue == rhs.hashValue)
    }
}
