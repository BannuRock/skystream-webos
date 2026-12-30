#!/usr/bin/env bash
# Reproducible local WSL2/Ubuntu build & IPK packaging script for SkyStream webOS 26 (LG UA82).
# Mirrors .github/workflows/build-webos-ipk.yml, verifies hashes & permissions,
# and restores temporary overlay edits to pubspec.yaml / pubspec.lock on exit.
#
# Run inside WSL2 Ubuntu on an ext4 filesystem (NOT /mnt/c or /mnt/d — impellerc
# requires POSIX chmod support on build outputs).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

SDK_ROOT="${WEBOS_SDK_ROOT:-$HOME/webos-sdk}"
NDK_INSTALL_DIR="${NDK_INSTALL_DIR:-$SDK_ROOT/ndk-11.4.0}"
ART_TARBALL="${CS3_ART_TARBALL:-$SDK_ROOT/cs3-art/runtime-aarch64-c5772ecbf0197ada.tar.gz}"
ART_SHA256="c5772ecbf0197adab2fbd751f583bc8ebb58a5e25a11f1713a12583307ad19d2"
BUNDLE_CS3_ART="${BUNDLE_CS3_ART:-1}"
BUNDLE_TORRSERVER="${BUNDLE_TORRSERVER:-1}"
COPY_TO_WINDOWS_DIR="${COPY_TO_WINDOWS_DIR:-}"

# Guard against building on NTFS (/mnt/*), which breaks impellerc chmod calls.
if [[ "$REPO_ROOT" == /mnt/* ]]; then
  echo "ERROR: Building from $REPO_ROOT (NTFS mount) fails with impellerc POSIX permission errors." >&2
  echo "Clone/copy the repo inside WSL2 ext4 (e.g. ~/projects/skystream-webos) and build there." >&2
  exit 1
fi

if ! command -v ares-package >/dev/null 2>&1; then
  echo "ERROR: ares-package not found in PATH. Install @webos-tools/cli inside WSL2 or export its bin path." >&2
  exit 1
fi

if [[ ! -d "$SDK_ROOT/flutter-webos/flutter/bin" ]]; then
  echo "ERROR: flutter-webos not found at $SDK_ROOT/flutter-webos. Run scripts/restore-webos-deps.sh first." >&2
  exit 1
fi

NDK_ENV="${WEBOS_FLUTTER_NDK_ENV:-$(ls "$NDK_INSTALL_DIR"/environment-setup-* 2>/dev/null | head -n1 || true)}"
if [[ -z "$NDK_ENV" || ! -f "$NDK_ENV" ]]; then
  echo "ERROR: webOS NDK environment script not found under $NDK_INSTALL_DIR." >&2
  echo "Run: INSTALL_NDK=1 ./scripts/restore-webos-deps.sh" >&2
  exit 1
fi

echo "=== 1. Git provenance ==="
git rev-parse --short HEAD
git status --short

VERSION="$(python3 -c 'import json; print(json.load(open("webos/meta/appinfo.json"))["version"])')"
APP_ID="$(python3 -c 'import json; print(json.load(open("webos/meta/appinfo.json"))["id"])')"
echo "Building $APP_ID version $VERSION"

# Save clean tracked files so the temporary webOS pubspec overlay is always reverted.
cleanup_overlay() {
  git checkout -- pubspec.yaml pubspec.lock macos/Flutter/GeneratedPluginRegistrant.swift 2>/dev/null || true
}
trap cleanup_overlay EXIT

export PATH="$SDK_ROOT/flutter-webos/flutter/bin:$SDK_ROOT/flutter-webos/bin:$PATH"
export FLUTTER_ROOT="$SDK_ROOT/flutter-webos/flutter"
# shellcheck disable=SC1090
source "$NDK_ENV"
export LDFLAGS="${LDFLAGS//--dyld-prefix=\/usr/}"

echo "=== 2. Cross-compile QuickJS-NG (libflutter_js_plugin.so) ==="
cmake -S packages/flutter_js_ng/webos -B build/quickjs-webos -DCMAKE_BUILD_TYPE=Release
cmake --build build/quickjs-webos -j"$(nproc)"
arm-webosmllib32-linux-gnueabi-strip --strip-unneeded build/quickjs-webos/libflutter_js_plugin.so

if [[ "$BUNDLE_TORRSERVER" == "1" ]]; then
  echo "=== 3. Cross-compile TorrServer-linux-arm ==="
  if ! command -v go >/dev/null 2>&1; then
    echo "ERROR: Go 1.26.x not found (needed when BUNDLE_TORRSERVER=1)." >&2
    exit 1
  fi
  mkdir -p "$REPO_ROOT/build/torrserver-webos"
  (
    cd packages/flutter_torrent_server/go_src
    CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 \
      go build -ldflags="-s -w" \
      -o "$REPO_ROOT/build/torrserver-webos/TorrServer-linux-arm" \
      ./cmd/torrserver
  )
fi

echo "=== 4. Apply overlay, pub get, l10n, codegen & release build ==="
chmod +x scripts/apply-webos-overlay.sh
./scripts/apply-webos-overlay.sh
flutter-webos pub get
flutter-webos gen-l10n
dart run build_runner build
flutter-webos build webos --release --target lib/main_webos.dart --dart-define=WEBOS=true

BUNDLE="build/webos/arm/release/bundle"
OUT_DIR="build/webos/arm/release/ipk-local"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

echo "=== 5. Trim desktop binaries & assemble runtime ==="
rm -rf "$BUNDLE/data/flutter_assets/assets/torrserver" \
       "$BUNDLE/data/flutter_assets/packages/flutter_torrent_server/assets/torrserver" \
       "$BUNDLE/data/flutter_assets/packages/cs3_engine/assets/engine" \
       "$BUNDLE/data/flutter_assets/packages/cs3_engine/assets/runtime"

cp build/quickjs-webos/libflutter_js_plugin.so "$BUNDLE/lib/libflutter_js_plugin.so"

if [[ "$BUNDLE_TORRSERVER" == "1" && -f build/torrserver-webos/TorrServer-linux-arm ]]; then
  mkdir -p "$BUNDLE/bin"
  cp build/torrserver-webos/TorrServer-linux-arm "$BUNDLE/bin/TorrServer-linux-arm"
  chmod 755 "$BUNDLE/bin/TorrServer-linux-arm"
fi

chmod 755 "$BUNDLE/skystream" "$BUNDLE/lib/"*.so
mkdir -p "$BUNDLE/appdata"
chmod 777 "$BUNDLE/appdata"

if [[ "$BUNDLE_CS3_ART" == "1" ]]; then
  if [[ ! -f "$ART_TARBALL" ]]; then
    echo "ERROR: ART tarball not found at $ART_TARBALL. Run scripts/restore-webos-deps.sh first." >&2
    exit 1
  fi
  ACTUAL_ART_SHA="$(sha256sum "$ART_TARBALL" | awk '{print $1}')"
  if [[ "$ACTUAL_ART_SHA" != "$ART_SHA256" ]]; then
    echo "ERROR: ART tarball SHA-256 mismatch (expected $ART_SHA256, got $ACTUAL_ART_SHA)" >&2
    exit 1
  fi
  rm -rf "$BUNDLE/runtime"
  mkdir -p "$BUNDLE/runtime"
  FIRST_ENTRY="$(python3 -c 'import sys, tarfile; tf = tarfile.open(sys.argv[1]); print(tf.next().name); tf.close()' "$ART_TARBALL")"
  if [[ "$FIRST_ENTRY" == runtime-aarch64* || "$FIRST_ENTRY" == ./runtime-aarch64* ]]; then
    tar -xzf "$ART_TARBALL" -C "$BUNDLE/runtime"
  else
    mkdir -p "$BUNDLE/runtime/runtime-aarch64"
    tar -xzf "$ART_TARBALL" -C "$BUNDLE/runtime/runtime-aarch64"
  fi
  chmod 755 "$BUNDLE/runtime/runtime-aarch64/lib/ld-musl-aarch64.so.1" \
            "$BUNDLE/runtime/runtime-aarch64/usr/bin/dalvikvm"
  if [[ -d "$BUNDLE/runtime/runtime-aarch64/bin" ]]; then
    find "$BUNDLE/runtime/runtime-aarch64/bin" -type f -exec chmod 755 {} +
  fi
fi

echo "=== 6. Package & verify IPK ==="
ares-package --no-minify "$BUNDLE" -o "$OUT_DIR"
IPK="$(ls "$OUT_DIR/${APP_ID}_${VERSION}_arm.ipk")"

echo "--- control ---"
ar p "$IPK" control.tar.gz | tar -xzO ./control 2>/dev/null || ar p "$IPK" control.tar.gz | tar -xzO control
echo "--- critical entries & permissions ---"
ar p "$IPK" data.tar.gz | tar -tzvf - | grep -E "appdata/$|skystream$|libapp\.so$|libflutter_js_plugin\.so$|TorrServer-linux-arm$|ld-musl-aarch64\.so\.1$|dalvikvm$|AOT\.json$"
echo "--- sha256 ---"
sha256sum "$IPK"

if [[ -n "$COPY_TO_WINDOWS_DIR" ]]; then
  mkdir -p "$COPY_TO_WINDOWS_DIR"
  cp -v "$IPK" "$COPY_TO_WINDOWS_DIR/"
fi

echo "Build complete: $IPK"
