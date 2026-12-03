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

set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
Usage: publish-with-oidc.sh

Runs trusted publishing end to end: builds and starts the example registry and
the test OIDC provider, publishes the first release with an account token,
trusts the provider, then publishes the next release with SwiftPM and
SWIFT_OIDC_TOKEN. Both servers stop when the script exits.

Environment:
  PACKAGE_ID              default exampleregistry.HelloWorld
  PACKAGE_DIR             default the registry's Fixtures/HelloWorld
  FIRST_VERSION           default 1.0.0, published with an account token
  VERSION                 default 1.0.1, published with SWIFT_OIDC_TOKEN
  OIDC_PROVIDER_PORT      default 8001
  SWIFT_PACKAGE_REGISTRY  default: build swift-package-registry from this repository
USAGE
  exit 64
}

[[ $# -eq 0 ]] || usage

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXAMPLES_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPO_ROOT="$(cd "$EXAMPLES_DIR/.." && pwd)"
REGISTRY_DIR="$EXAMPLES_DIR/package-registry"
PROVIDER_DIR="$EXAMPLES_DIR/oidc-provider"
TLS_CERT="$REGISTRY_DIR/certs/cert.pem"
TLS_KEY="$REGISTRY_DIR/certs/key.pem"

PACKAGE_ID="${PACKAGE_ID:-exampleregistry.HelloWorld}"
PACKAGE_DIR="${PACKAGE_DIR:-$REGISTRY_DIR/Fixtures/HelloWorld}"
FIRST_VERSION="${FIRST_VERSION:-1.0.0}"
VERSION="${VERSION:-1.0.1}"
OIDC_PROVIDER_PORT="${OIDC_PROVIDER_PORT:-8001}"

SCOPE="${PACKAGE_ID%%.*}"
NAME="${PACKAGE_ID#*.}"
REGISTRY_URL="https://localhost:8000"
OIDC_PROVIDER_URL="https://localhost:$OIDC_PROVIDER_PORT"
SUBJECT_PREFIX="repo:$SCOPE/$NAME:ref:refs/tags/"
ACCEPT_JSON="Accept: application/vnd.swift.registry.v1+json"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/trusted-publishing.XXXXXX")"
SERVER_PIDS=()

log() {
  printf '==> %s\n' "$*" >&2
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

stop_servers() {
  local pid
  for pid in ${SERVER_PIDS[@]+"${SERVER_PIDS[@]}"}; do
    kill "$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  log "Server logs: $WORK_DIR"
}

trap stop_servers EXIT
trap 'exit 130' INT TERM

is_listening() {
  curl -sk -o /dev/null --max-time 2 "$1"
}

request() {
  local response
  if ! response="$(curl -sSk --fail-with-body "$@")"; then
    fail "request failed: $response"
  fi
  printf '%s' "$response"
}

bin_path() {
  echo "$(swift build --package-path "$1" --show-bin-path)/$2"
}

start_server() {
  local name="$1" directory="$2"
  shift 2
  (cd "$directory" && exec "$@") >"$WORK_DIR/$name.log" 2>&1 &
  SERVER_PIDS+=($!)
}

wait_for() {
  local name="$1" url="$2" pid="$3" attempt
  for attempt in $(seq 1 120); do
    curl -sfk -o /dev/null --max-time 2 "$url" && return 0
    if ! kill -0 "$pid" 2>/dev/null; then
      cat "$WORK_DIR/$name.log" >&2
      fail "$name exited before it was ready"
    fi
    sleep 0.5
  done
  cat "$WORK_DIR/$name.log" >&2
  fail "$name did not become ready at $url"
}

for tool in curl jq swift zip; do
  command -v "$tool" >/dev/null || fail "$tool is required"
done
[[ -f "$TLS_CERT" && -f "$TLS_KEY" ]] ||
  fail "no TLS certificate. Run $REGISTRY_DIR/scripts/generate-cert.sh and trust it (see the registry README)."
! is_listening "$REGISTRY_URL" || fail "something is already listening on $REGISTRY_URL"
! is_listening "$OIDC_PROVIDER_URL" || fail "something is already listening on $OIDC_PROVIDER_URL"

log "Building the registry and the OIDC provider"
swift build --package-path "$REGISTRY_DIR" --product PackageRegistryServer
swift build --package-path "$PROVIDER_DIR" --product OIDCProviderServer
if [[ -n "${SWIFT_PACKAGE_REGISTRY:-}" ]]; then
  PUBLISHER="$SWIFT_PACKAGE_REGISTRY"
else
  log "Building swift-package-registry from $REPO_ROOT"
  swift build --package-path "$REPO_ROOT" --product swift-package-registry
  PUBLISHER="$(bin_path "$REPO_ROOT" swift-package-registry)"
fi

log "Starting $REGISTRY_URL and $OIDC_PROVIDER_URL"
start_server registry "$REGISTRY_DIR" "$(bin_path "$REGISTRY_DIR" PackageRegistryServer)"
start_server oidc-provider "$PROVIDER_DIR" "$(bin_path "$PROVIDER_DIR" OIDCProviderServer)" \
  --port "$OIDC_PROVIDER_PORT" --tls-cert "$TLS_CERT" --tls-key "$TLS_KEY"
wait_for registry "$REGISTRY_URL/availability" "${SERVER_PIDS[0]}"
wait_for oidc-provider "$OIDC_PROVIDER_URL/.well-known/openid-configuration" "${SERVER_PIDS[1]}"

log "Creating an account"
ACCOUNT_TOKEN="$(request -X POST "$REGISTRY_URL/users" -d '{"email":"publisher@example.com"}' | jq -er .token)"

log "Publishing $PACKAGE_ID $FIRST_VERSION with the account token"
(cd "$(dirname "$PACKAGE_DIR")" &&
  zip -qr "$WORK_DIR/source.zip" "$(basename "$PACKAGE_DIR")" -x "$(basename "$PACKAGE_DIR")/.build/*")
request -X PUT "$REGISTRY_URL/$SCOPE/$NAME/$FIRST_VERSION" \
  -H "$ACCEPT_JSON" -H "Authorization: Bearer $ACCOUNT_TOKEN" \
  -F "source-archive=@$WORK_DIR/source.zip;type=application/zip" >/dev/null

log "Trusting $OIDC_PROVIDER_URL for ${SUBJECT_PREFIX}{version}"
request -X POST "$REGISTRY_URL/$SCOPE/$NAME/oidc/trusted-publishers" \
  -H "Authorization: Bearer $ACCOUNT_TOKEN" \
  -d "$(jq -cn --arg iss "$OIDC_PROVIDER_URL" --arg sub "${SUBJECT_PREFIX}{version}" \
    '{issuer: $iss, claims: {sub: $sub}}')" >/dev/null

log "Minting an OIDC token for ${SUBJECT_PREFIX}$VERSION"
OIDC_TOKEN="$(request -X POST "$OIDC_PROVIDER_URL/token" -H 'Content-Type: application/json' \
  -d "$(jq -cn --arg aud "$REGISTRY_URL" --arg sub "${SUBJECT_PREFIX}$VERSION" '{aud: $aud, sub: $sub}')" |
  jq -er .token)"

log "Publishing $PACKAGE_ID $VERSION with SWIFT_OIDC_TOKEN"
(cd "$PACKAGE_DIR" &&
  SWIFT_OIDC_TOKEN="$OIDC_TOKEN" "$PUBLISHER" publish "$PACKAGE_ID" "$VERSION" --url "$REGISTRY_URL")

request -H "$ACCEPT_JSON" "$REGISTRY_URL/$SCOPE/$NAME/$VERSION" >/dev/null
log "Done: $PACKAGE_ID $VERSION was published through trusted publishing"
