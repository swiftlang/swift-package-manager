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

print("sharedMajor: \(LibOne.sharedMajor) \(LibTwo.sharedMajor)   (expected 1 2)")
print("token types: \(LibOne.tokenTypeName), \(LibTwo.tokenTypeName)   (expected Shared_v1.Token, Shared_v2.Token)")
print("LibOne log: \(LibOne.registerAndDump())")
print("LibTwo log: \(LibTwo.registerAndDump())   (expected only v2:LibTwo)")

// The root can still see both majors' types, but only as opaque values returned from library APIs.
print("root-visible token types: \(String(reflecting: type(of: LibOne.makeToken("x")))), \(String(reflecting: type(of: LibTwo.makeToken("x"))))")
