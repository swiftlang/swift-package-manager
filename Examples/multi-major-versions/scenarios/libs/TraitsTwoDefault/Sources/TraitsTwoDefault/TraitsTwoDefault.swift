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

import SharedT

public enum TraitsTwoDefault {
    /// Which major of SharedT this library was compiled against.
    public static var sharedMajor: Int { SharedTInfo.major }
    /// The traits that major of SharedT was compiled with.
    public static var traitsSeen: [String] { SharedTInfo.enabledTraits }
}
