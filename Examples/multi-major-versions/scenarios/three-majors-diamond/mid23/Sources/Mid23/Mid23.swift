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

import LibTwo
import LibThree

public enum Mid23 {
    public static var report: String { "Mid23 sees LibTwo=\(LibTwo.sharedMajor) LibThree=\(LibThree.sharedMajor)" }
    public static func touch() -> [String] {
        _ = LibThree.registerAndDump()
        return LibTwo.registerAndDump()
    }
}
