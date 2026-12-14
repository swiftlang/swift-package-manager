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

public struct Triple: CustomStringConvertible {
    public var arch: Substring
    public var vendor: Substring
    public var os: Substring
    public var env: Substring?

    public init(string: String) {
        let components = string.split(separator: "-")
        self.arch = components[0]
        self.vendor = components[1]
        self.os = components[2]
        self.env = components.count > 3 ? components[3] : nil
    }

    public var description: String {
        let triple = "\(arch)-\(vendor)-\(os)"
        if let env {
            return triple + "-\(env)"
        } else {
            return triple
        }
    }
}
