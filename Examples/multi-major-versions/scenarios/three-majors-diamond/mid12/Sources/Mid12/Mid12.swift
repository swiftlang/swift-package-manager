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

import LibOne
import LibTwo

public enum Mid12 {
    public static var report: String { "Mid12 sees LibOne=\(LibOne.sharedMajor) LibTwo=\(LibTwo.sharedMajor)" }
    public static func touch() -> [String] {
        _ = LibOne.registerAndDump()
        return LibTwo.registerAndDump()
    }
}
