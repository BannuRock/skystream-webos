#!/usr/bin/env bash
# Downloads and SHA-256-verifies external LG webOS 26 build dependencies (NDK 11.4.0
# and sostk AArch64 ART runtime) into $WEBOS_SDK_ROOT (default: $HOME/webos-sdk).
#
# Run inside WSL2 Ubuntu (x86_64) or native Ubuntu 22.04/24.04.
# Does NOT silently execute or install unverified downloads.
set -euo pipefail

SDK_ROOT="${WEBOS_SDK_ROOT:-$HOME/webos-sdk}"
NDK_DIR="$SDK_ROOT/ndk"
NDK_INSTALL_DIR="$SDK_ROOT/ndk-11.4.0"
ART_DIR="$SDK_ROOT/cs3-art"

NDK_URL="https://github.com/lg-flutter-webos/ndk/releases/download/11.4.0/webos-ndk-flutter-starfish-x86_64-ca9v1-11.4.0.sh"
NDK_FILE="$NDK_DIR/webos-ndk-flutter-starfish-x86_64-ca9v1-11.4.0.sh"
NDK_SHA256="d64cf51ddea6f2e1ef1d56b163d7bfc03850b2516600555a90e05e1352176ca2"

ART_URL="https://github.com/sostk/cloudstream-webos-native/releases/download/v1.1.1/runtime-aarch64-c5772ecbf0197ada.tar.gz"
ART_FILE="$ART_DIR/runtime-aarch64-c5772ecbf0197ada.tar.gz"
ART_SHA256="c5772ecbf0197adab2fbd751f583bc8ebb58a5e25a11f1713a12583307ad19d2"

INSTALL_NDK="${INSTALL_NDK:-0}"
BUNDLE_ART="${BUNDLE_ART:-1}"

verify_sha256() {
  local file="$1"
  local expected="$2"
  local actual
  actual="$(sha256sum "$file" | awk '{print $1}')"
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: SHA-256 mismatch for $file" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    exit 1
  fi
  echo "OK (SHA-256 verified): $file"
}

mkdir -p "$SDK_ROOT" "$NDK_DIR" "$ART_DIR"

echo "=== 1. lg-flutter-webos/flutter-webos (Flutter 3.47.9) ==="
if [[ ! -d "$SDK_ROOT/flutter-webos/.git" ]]; then
  git clone --depth=1 https://github.com/lg-flutter-webos/flutter-webos.git "$SDK_ROOT/flutter-webos"
else
  echo "Already present: $SDK_ROOT/flutter-webos"
fi

echo "=== 2. webOS NDK 11.4.0 (355 MB) ==="
if [[ ! -f "$NDK_FILE" ]]; then
  curl -fL --retry 3 -o "$NDK_FILE" "$NDK_URL"
fi
verify_sha256 "$NDK_FILE" "$NDK_SHA256"
chmod +x "$NDK_FILE"

if [[ "$INSTALL_NDK" == "1" ]]; then
  if [[ -d "$NDK_INSTALL_DIR" ]]; then
    echo "NDK already extracted at $NDK_INSTALL_DIR"
  else
    echo "Installing NDK 11.4.0 into $NDK_INSTALL_DIR ..."
    "$NDK_FILE" -d "$NDK_INSTALL_DIR" -y
  fi
else
  echo "NOTE: Re-run with INSTALL_NDK=1 after reviewing LG's SDK license to extract NDK to $NDK_INSTALL_DIR."
fi

if [[ "$BUNDLE_ART" == "1" ]]; then
  echo "=== 3. sostk AArch64 ART runtime v1.1.1 (77 MB) ==="
  if [[ ! -f "$ART_FILE" ]]; then
    curl -fL --retry 3 -o "$ART_FILE" "$ART_URL"
  fi
  verify_sha256 "$ART_FILE" "$ART_SHA256"
fi

cat <<EOF

Done. Export these in your WSL2 shell before building:
  export WEBOS_SDK_ROOT="$SDK_ROOT"
  export PATH="$SDK_ROOT/flutter-webos/flutter/bin:$SDK_ROOT/flutter-webos/bin:\$PATH"
  export FLUTTER_ROOT="$SDK_ROOT/flutter-webos/flutter"
  export WEBOS_FLUTTER_NDK_ENV="\$(ls $NDK_INSTALL_DIR/environment-setup-* | head -n1)"
  export CS3_ART_TARBALL="$ART_FILE"
EOF
