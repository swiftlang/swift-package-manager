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

// Written against the plain module name; the prototype is expected to alias it behind the scenes.
import Shared

public enum LibThree {
    /// Which Shared major this library was actually compiled against.
    public static var sharedMajor: Int { SharedInfo.major }

    /// Public API that exposes a type from Shared 3.x.
    public static func makeToken(_ value: String) -> Token { Token(value) }
    public static func describe(_ token: Token) -> String { "LibThree sees \(token)" }

    /// Touches Shared's process-global state, then returns everything that state contains.
    public static func registerAndDump() -> [String] {
        SharedInfo.register("LibThree")
        return SharedInfo.registry
    }

    public static var tokenTypeName: String { SharedInfo.tokenTypeName }
}
