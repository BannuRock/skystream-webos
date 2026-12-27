#!/usr/bin/env bash
# Sets up prerequisites for building SkyStream TV for LG UA82 (webOS 26, fw 43.22.74)
# using LG's official lg-flutter-webos/flutter-webos SDK.
set -euo pipefail

SDK_ROOT="${WEBOS_SDK_ROOT:-$HOME/webos-sdk}"
mkdir -p "$SDK_ROOT"

echo "==> Checking host OS (Ubuntu 22.04/24.04/26.04 recommended by LG)"
cat /etc/os-release | grep -E "^(NAME|VERSION)=" || true

echo "==> Cloning lg-flutter-webos/flutter-webos if missing"
if [[ ! -d "$SDK_ROOT/flutter-webos" ]]; then
  git clone --depth=1 https://github.com/lg-flutter-webos/flutter-webos.git "$SDK_ROOT/flutter-webos"
fi

echo "==> Next manual steps (requires LG webOS NDK 11.4.0 & ares >= 3.2.4):"
cat <<EOF
  1. Export flutter-webos on PATH:
       export PATH="$SDK_ROOT/flutter-webos/bin:\$PATH"
  2. Install Node 16 + @webos-tools/cli (ares >= 3.2.4) per LG docs:
       https://webostv.developer.lge.com/develop/tools/cli-installation
  3. Install webOS NDK 11.4.0 from lg-flutter-webos/ndk and source it:
       source /path/to/webos-ndk-11.4.0/environment-setup-*
       export WEBOS_FLUTTER_NDK_ENV=/path/to/webos-ndk-11.4.0/environment-setup-*
  4. Verify & precache engine artifacts:
       flutter-webos doctor -v
       flutter-webos precache -f
  5. Register your LG UA82 TV (Developer Mode app ON, Key Server ON):
       ares-setup-device
       flutter-webos devices
  6. (Optional .cs3 support) Download or build AArch64 ART runtime from
     sostk/cloudstream-webos-native into webos/runtime/runtime-aarch64/
     (see docs/WEBOS_UA82_SETUP.md).
  7. Merge webos/pubspec.webos.yaml deps into pubspec.yaml and build:
       flutter-webos build webos --release
       ares-install -d <your_ua82_device_name> build/webos/org.skystream.webos_0.1.0_*.ipk
EOF
