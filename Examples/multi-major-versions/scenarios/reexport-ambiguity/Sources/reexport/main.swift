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

import ReOne
#if BOTH
import ReTwo
#endif

// Token reaches the root only through ReOne's `@_exported import Shared` (1.x).
let token = Token("via re-export")
print("token type: \(String(reflecting: type(of: token)))")

#if BOTH
// With ReTwo imported as well, both Shared_v1.Token and Shared_v2.Token are visible unqualified.
// Qualifying by the renamed module is the only way out: `Shared_v1.Token` / `Shared_v2.Token`.
#endif
