#!/bin/bash
##===----------------------------------------------------------------------===##
##
## This source file is part of the Swift open source project
##
## Copyright (c) 2026 Apple Inc. and the Swift project authors
## Licensed under Apache License v2.0 with Runtime Library Exception
##
## See http://swift.org/LICENSE.txt for license information
## See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
##
##===----------------------------------------------------------------------===##

# Creates the local git repositories the limitation examples depend on, so nothing needs the network.
#
#   /tmp/multi-major-fixtures/Shared   tags 1.0.0 2.0.0 3.0.0   (two Swift modules: Shared -> SharedSupport)
#   /tmp/multi-major-fixtures/SharedC  tags 1.0.0 2.0.0         (Swift module wrapping a C target)
#   /tmp/multi-major-fixtures/SharedT  tags 1.0.0 2.0.0         (traits; the declared trait list differs per major)
#
# The Package.swift files in this directory reference these as file:///tmp/multi-major-fixtures/<name>.
# With no arguments every fixture is wiped and recreated (new commits, so stale `.build` / `Package.resolved` in the
# examples must be deleted). Pass fixture names to recreate only those and leave the rest untouched:
#   ./setup-fixtures.sh SharedT
set -euo pipefail

ROOT=/tmp/multi-major-fixtures
mkdir -p "$ROOT"

WANTED=("$@")
want() {
  [ ${#WANTED[@]} -eq 0 ] && return 0
  local name
  for name in "${WANTED[@]}"; do [ "$name" = "$1" ] && return 0; done
  return 1
}

commit_and_tag() {
  local dir=$1 tag=$2
  git -C "$dir" add -A
  git -C "$dir" -c user.name=fixture -c user.email=fixture@example.com commit -q -m "release $tag"
  git -C "$dir" tag "$tag"
}

# --- Shared ------------------------------------------------------------------------------------
# Every major has the same shape (so the same module names collide) but differs in API and in a
# piece of process-global state, which lets the examples observe which major a caller really got.
make_shared() {
  local major=$1
  local dir=$ROOT/Shared
  [ -d "$dir/.git" ] || git -C "$ROOT" init -q Shared
  find "$dir" -mindepth 1 -maxdepth 1 -not -name .git -exec rm -rf {} +
  mkdir -p "$dir/Sources/Shared" "$dir/Sources/SharedSupport"

  cat > "$dir/Package.swift" <<EOF
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Shared",
    products: [
        .library(name: "Shared", targets: ["Shared"]),
    ],
    targets: [
        .target(name: "SharedSupport"),
        .target(name: "Shared", dependencies: ["SharedSupport"]),
    ]
)
EOF

  cat > "$dir/Sources/SharedSupport/Support.swift" <<EOF
public enum SharedSupport {
    public static let major = $major
    /// Process-global state. If two majors really are separate modules, each gets its own copy.
    public static var log: [String] = []
}
EOF

  cat > "$dir/Sources/Shared/Shared.swift" <<EOF
import SharedSupport

public struct Token: CustomStringConvertible {
    public let value: String
    public init(_ value: String) { self.value = value }
    public var description: String { "Token(v$major):\(value)" }
}

public enum SharedInfo {
    public static let major = SharedSupport.major
    public static func register(_ name: String) { SharedSupport.log.append("v$major:\(name)") }
    public static var registry: [String] { SharedSupport.log }
    /// Module-qualified name of Token, e.g. "Shared_v2.Token" once aliasing has been applied.
    public static var tokenTypeName: String { String(reflecting: Token.self) }
}
EOF

  # API that only exists in some majors.
  if [ "$major" = 1 ]; then
    cat >> "$dir/Sources/Shared/Shared.swift" <<EOF

extension SharedInfo {
    /// Removed in 2.0.0.
    public static func legacyOnly() -> String { "legacyOnly (v1)" }
}
EOF
  else
    cat >> "$dir/Sources/Shared/Shared.swift" <<EOF

extension SharedInfo {
    /// Added in 2.0.0.
    public static func modernOnly() -> String { "modernOnly (v$major)" }
}
EOF
  fi

  commit_and_tag "$dir" "$major.0.0"
}

if want Shared; then
  rm -rf "$ROOT/Shared"
  for major in 1 2 3; do make_shared "$major"; done
fi

# --- SharedC -----------------------------------------------------------------------------------
# Both majors define the same C symbols. Module aliasing only renames Swift modules, so linking
# both majors into one binary should hit a duplicate-symbol error.
make_shared_c() {
  local major=$1
  local dir=$ROOT/SharedC
  [ -d "$dir/.git" ] || git -C "$ROOT" init -q SharedC
  find "$dir" -mindepth 1 -maxdepth 1 -not -name .git -exec rm -rf {} +
  mkdir -p "$dir/Sources/SharedC" "$dir/Sources/CSharedC/include"

  cat > "$dir/Package.swift" <<EOF
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SharedC",
    products: [
        .library(name: "SharedC", targets: ["SharedC"]),
    ],
    targets: [
        .target(name: "CSharedC"),
        .target(name: "SharedC", dependencies: ["CSharedC"]),
    ]
)
EOF

  cat > "$dir/Sources/CSharedC/include/CSharedC.h" <<EOF
#ifndef CSHAREDC_H
#define CSHAREDC_H
int shared_c_version(void);
#endif
EOF

  cat > "$dir/Sources/CSharedC/CSharedC.c" <<EOF
#include "CSharedC.h"
int shared_c_version(void) { return $major; }
EOF

  cat > "$dir/Sources/SharedC/SharedC.swift" <<EOF
import CSharedC

public enum SharedCInfo {
    public static var major: Int { Int(shared_c_version()) }
}
EOF

  commit_and_tag "$dir" "$major.0.0"
}

if want SharedC; then
  rm -rf "$ROOT/SharedC"
  for major in 1 2; do make_shared_c "$major"; done
fi

# --- SharedT -----------------------------------------------------------------------------------
# A package whose DECLARED TRAITS differ per major, to see how trait enablement behaves when different majors
# of one package offer different traits:
#   1.x  traits: Logging (default), Legacy
#   2.x  traits: Metrics (default), Tracing
# Each enabled trait becomes a compilation condition, so the module reports which traits it was built with.
# Traits need tools-version 6.1.
make_shared_t() {
  local major=$1
  local dir=$ROOT/SharedT
  [ -d "$dir/.git" ] || git -C "$ROOT" init -q SharedT
  find "$dir" -mindepth 1 -maxdepth 1 -not -name .git -exec rm -rf {} +
  mkdir -p "$dir/Sources/SharedT"

  if [ "$major" = 1 ]; then
    cat > "$dir/Package.swift" <<EOF
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "SharedT",
    products: [
        .library(name: "SharedT", targets: ["SharedT"]),
    ],
    traits: [
        .default(enabledTraits: ["Logging"]),
        .trait(name: "Logging"),
        .trait(name: "Legacy"),
    ],
    targets: [
        .target(name: "SharedT"),
    ]
)
EOF
  else
    cat > "$dir/Package.swift" <<EOF
// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "SharedT",
    products: [
        .library(name: "SharedT", targets: ["SharedT"]),
    ],
    traits: [
        .default(enabledTraits: ["Metrics"]),
        .trait(name: "Metrics"),
        .trait(name: "Tracing"),
    ],
    targets: [
        .target(name: "SharedT"),
    ]
)
EOF
  fi

  # The same source in every major: a condition that this major does not declare is simply never defined.
  cat > "$dir/Sources/SharedT/SharedT.swift" <<EOF
public enum SharedTInfo {
    public static let major = $major

    /// The traits this module was compiled with (each enabled trait is a compilation condition).
    public static var enabledTraits: [String] {
        var result: [String] = []
        #if Logging
        result.append("Logging")
        #endif
        #if Legacy
        result.append("Legacy")
        #endif
        #if Metrics
        result.append("Metrics")
        #endif
        #if Tracing
        result.append("Tracing")
        #endif
        return result
    }
}
EOF

  commit_and_tag "$dir" "$major.0.0"
}

if want SharedT; then
  rm -rf "$ROOT/SharedT"
  for major in 1 2; do make_shared_t "$major"; done
fi

echo "Fixtures in $ROOT:"
for dir in "$ROOT"/*/; do
  [ -d "$dir/.git" ] || continue
  echo "  $(basename "$dir"): $(git -C "$dir" tag | tr '\n' ' ')"
done
