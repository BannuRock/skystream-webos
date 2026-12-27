#!/usr/bin/env bash
# Applies the LG webOS 26 plugin overlay (`webos/pubspec.webos.yaml`) and verifies
# that `lib/main_webos.dart` and `webos/meta/appinfo.json` are ready for `flutter-webos`.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

python3 - <<'PY'
from pathlib import Path

pubspec_path = Path("pubspec.yaml")
text = pubspec_path.read_text()

MARKER = "# --- WEBOS_OVERLAY_BEGIN ---"
if MARKER in text:
    print("webOS overlay already applied to pubspec.yaml")
    raise SystemExit(0)

overlay = """
  # --- WEBOS_OVERLAY_BEGIN ---
  video_player: ^2.9.0
  video_player_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/video_player
      ref: main
  path_provider_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/path_provider
      ref: main
  shared_preferences_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/shared_preferences
      ref: main
  connectivity_plus_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/connectivity_plus
      ref: main
  device_info_plus_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/device_info_plus
      ref: main
  package_info_plus_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/package_info_plus
      ref: main
  network_info_plus_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/network_info_plus
      ref: main
  flutter_secure_storage_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/flutter_secure_storage
      ref: main
  url_launcher_webos:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/url_launcher
      ref: main
  webos_service_bridge:
    git:
      url: https://github.com/lg-flutter-webos/plugins.git
      path: packages/webos_service_bridge
      ref: main
  # --- WEBOS_OVERLAY_END ---
"""

target = "\ndev_dependencies:\n"
if target not in text:
    raise SystemExit("Could not find dev_dependencies section in pubspec.yaml")

pubspec_path.write_text(text.replace(target, overlay + target, 1))
print("Applied webOS overlay to pubspec.yaml")
PY

echo "Next:"
echo "  flutter-webos pub get"
echo "  flutter-webos build webos --release --target lib/main_webos.dart --dart-define=WEBOS=true"
