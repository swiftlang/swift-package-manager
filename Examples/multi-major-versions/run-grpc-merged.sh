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

# Runs scenario s08: one local `grpc-swift` package with grpc-swift's 1.x as 1.x and grpc-swift-2's source as 2.0.0,
# plus two adapter packages that each depend on one major. Everything stays local: nothing is pushed anywhere.
#
#   ./run-grpc-merged.sh [--grpc1-tag TAG] [--grpc2-tag TAG]        clone both remotes (read-only), newest tags by default
#   ./run-grpc-merged.sh <grpc-swift-repo> <1.x-tag> <grpc-swift-2-repo> <2.0-tag>    use local clones instead
#
# Remote mode shallow-clones each repo into a temp dir, removes its `origin` remote so nothing could be pushed, and
# publishes the trees into the local mirror (a throwaway git repo under /tmp registered for the grpc-swift URL).
# Local mode checks your clones out into temporary git worktrees and removes them afterwards.
# Env: GRPC1_URL, GRPC2_URL (default github.com/grpc/grpc-swift.git and github.com/grpc/grpc-swift-2.git), SKIP_BUILD=1
# to skip rebuilding swift-build, SWIFT_BUILD, MULTIMAJOR_MIRROR, MULTIMAJOR_WORK (see run.py).
set -euo pipefail

usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }

GRPC1_URL=${GRPC1_URL:-https://github.com/grpc/grpc-swift.git}
GRPC2_URL=${GRPC2_URL:-https://github.com/grpc/grpc-swift-2.git}
GRPC1_TAG="" GRPC2_TAG="" GRPC1_REPO="" GRPC2_REPO="" MODE=remote

if [ $# -eq 4 ] && [[ $1 != --* ]]; then
  MODE=local GRPC1_REPO=$1 GRPC1_TAG=$2 GRPC2_REPO=$3 GRPC2_TAG=$4
else
  while [ $# -gt 0 ]; do
    case $1 in
      --grpc1-tag) GRPC1_TAG=${2:?}; shift 2 ;;
      --grpc2-tag) GRPC2_TAG=${2:?}; shift 2 ;;
      *) usage ;;
    esac
  done
fi

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/../.." && pwd)
WORK=${MULTIMAJOR_WORK:-/tmp/multi-major-corpus/work}
TMP=$(mktemp -d /tmp/grpc-merged.XXXXXX)

cleanup() {
  if [ "$MODE" = local ]; then
    git -C "$GRPC1_REPO" worktree remove --force "$TMP/grpc1" 2>/dev/null || true
    git -C "$GRPC2_REPO" worktree remove --force "$TMP/grpc2" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

# Newest tag for a major: stable (x.y.z) tags first; falls back to prereleases if the major has none yet.
newest_tag() {
  local url=$1 major=$2 tags pick
  tags=$(git ls-remote --tags --refs "$url" | sed 's|.*refs/tags/||')
  pick=$(echo "$tags" | grep -E "^v?$major\.[0-9]+\.[0-9]+$" | sort -V | tail -1 || true)
  [ -n "$pick" ] || pick=$(echo "$tags" | grep -E "^v?$major\." | sort -V | tail -1 || true)
  [ -n "$pick" ] || { echo "no $major.x tag found at $url" >&2; exit 1; }
  echo "$pick"
}

clone_remote() { # url tag dest
  git clone -q --depth 1 --branch "$2" "$1" "$3"
  git -C "$3" remote remove origin   # nothing in this directory can be pushed anywhere
}

if [ "${SKIP_BUILD:-0}" != 1 ]; then
  echo "==> Building swift-build"
  (cd "$REPO_ROOT" && swift build --product swift-build)
fi

if [ "$MODE" = remote ]; then
  [ -n "$GRPC1_TAG" ] || GRPC1_TAG=$(newest_tag "$GRPC1_URL" 1)
  [ -n "$GRPC2_TAG" ] || GRPC2_TAG=$(newest_tag "$GRPC2_URL" 2)
  echo "==> Cloning $GRPC1_URL @ $GRPC1_TAG (read-only)"
  clone_remote "$GRPC1_URL" "$GRPC1_TAG" "$TMP/grpc1"
  echo "==> Cloning $GRPC2_URL @ $GRPC2_TAG (read-only)"
  clone_remote "$GRPC2_URL" "$GRPC2_TAG" "$TMP/grpc2"
else
  echo "==> Creating worktrees ($GRPC1_TAG, $GRPC2_TAG)"
  git -C "$GRPC1_REPO" worktree add --detach "$TMP/grpc1" "$GRPC1_TAG" >/dev/null
  git -C "$GRPC2_REPO" worktree add --detach "$TMP/grpc2" "$GRPC2_TAG" >/dev/null
fi

export GRPC1_DIR=$TMP/grpc1 GRPC2_DIR=$TMP/grpc2

cd "$HERE"
echo "==> Rebuilding baseline mirror"
python3 run.py init

echo "==> Running s08-grpc-merged (grpc 1 = $GRPC1_TAG, grpc 2 = $GRPC2_TAG)"
status=0
python3 run.py run s08-grpc-merged || status=$?

LOG=$WORK/s08-grpc-merged/output.log
echo
echo "==> Filtered log ($LOG)"
if [ -f "$LOG" ]; then
  grep -v 'MultiMajor\]\[TRAITS\|MultiMajor\]\[DEBUG' "$LOG" || true
fi
exit $status
