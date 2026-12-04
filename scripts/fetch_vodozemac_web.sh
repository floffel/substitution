#!/usr/bin/env bash
#
# Vendors the prebuilt vodozemac WebAssembly bindings into web/pkg/.
#
# The matrix SDK only builds its Encryption object when vodozemac reports itself as
# initialized (see the `vod.isInitialized()` gate in Client.init), and on web that means
# loading web/pkg/vodozemac_bindings_dart.js + _bg.wasm at runtime. Those two files are not
# part of the pub package, so they have to be fetched before `flutter build web` /
# `flutter test --platform=chrome`.
#
# Usage:
#   scripts/fetch_vodozemac_web.sh            # fetch, or no-op when already present
#   scripts/fetch_vodozemac_web.sh --force    # re-download
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_DIR="$REPO_ROOT/web/pkg"

# The Dart bindings and the compiled library must be the same version, so the version is read
# from the lockfile and the digest is pinned here: bump both together.
# https://github.com/famedly/dart-vodozemac/releases
# (a case statement, because macOS still ships bash 3.2)
expected_digest_for() {
  case "$1" in
    0.10.0) echo "de4a8c2973930429caaa0a6920bbca166199f9da681ed01b3ded0bebfb74100d" ;;
  esac
}

force=0
if [[ "${1:-}" == "--force" ]]; then
  force=1
  shift
fi
if [[ $# -gt 0 ]]; then
  echo "usage: ${0##*/} [--force]" >&2
  exit 2
fi

locked_version() {
  awk '
    /^  vodozemac:/ { found = 1; next }
    found && /^    version: / { gsub(/[" ]/, "", $2); print $2; exit }
  ' "$REPO_ROOT/pubspec.lock"
}

version="$(locked_version)"
if [[ -z "$version" ]]; then
  echo "error: could not find the vodozemac version in pubspec.lock" >&2
  exit 1
fi

expected="$(expected_digest_for "$version")"
if [[ -z "$expected" ]]; then
  cat >&2 <<MESSAGE
error: no vendored web build pinned for vodozemac $version.

  1. Download https://github.com/famedly/dart-vodozemac/releases/download/v${version}/SHA256SUMS
  2. Copy the digest of vodozemac-web.zip into EXPECTED_SHA256 in ${0##*/}
MESSAGE
  exit 1
fi

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

wasm="$TARGET_DIR/vodozemac_bindings_dart_bg.wasm"
if [[ $force -eq 0 && -f "$wasm" && -f "$TARGET_DIR/vodozemac_bindings_dart.js" ]]; then
  echo "vodozemac web bindings for $version already vendored in web/pkg/"
  exit 0
fi

command -v curl >/dev/null 2>&1 || { echo "error: curl is required" >&2; exit 1; }
command -v unzip >/dev/null 2>&1 || { echo "error: unzip is required" >&2; exit 1; }

url="https://github.com/famedly/dart-vodozemac/releases/download/v${version}/vodozemac-web.zip"
tmp="$(mktemp -t vodozemac-web).zip"
trap 'rm -f "$tmp"' EXIT

echo "fetching vodozemac $version web bindings"
curl -fsSL --retry 3 -o "$tmp" "$url"

actual="$(sha256_of "$tmp")"
if [[ "$actual" != "$expected" ]]; then
  echo "error: checksum mismatch for vodozemac-web.zip $version" >&2
  echo "  expected $expected" >&2
  echo "  actual   $actual" >&2
  exit 1
fi

mkdir -p "$TARGET_DIR"
unzip -q -o "$tmp" -d "$TARGET_DIR"

echo "vendored vodozemac $version -> web/pkg/"
ls -1 "$TARGET_DIR"
