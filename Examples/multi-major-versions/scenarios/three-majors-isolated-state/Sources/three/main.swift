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
import LibThree

print("sharedMajor: \(LibOne.sharedMajor) \(LibTwo.sharedMajor) \(LibThree.sharedMajor)   (expected 1 2 3)")
print("token types: \(LibOne.tokenTypeName), \(LibTwo.tokenTypeName), \(LibThree.tokenTypeName)")

// Each call appends to its own major's log, so a merged log would show entries from the other libraries.
// LibOne is called a second time at the end to confirm its log accumulates independently.
print("LibOne   log: \(LibOne.registerAndDump())")
print("LibTwo   log: \(LibTwo.registerAndDump())")
print("LibThree log: \(LibThree.registerAndDump())")
print("LibOne   log: \(LibOne.registerAndDump())   (expected [v1:LibOne, v1:LibOne])")
