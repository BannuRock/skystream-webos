/// Dedicated LG webOS 26 (UA82) entrypoint binding `video_player_webos`
/// via `webOsMediaBackendFactoryProvider`.
///
/// Build with:
///   flutter-webos build webos --release --target lib/main_webos.dart --dart-define=WEBOS=true
library;

import 'package:flutter/material.dart';
import 'package:skystream/core/utils/app_utils.dart';
import 'package:skystream/core/webos/webos_video_player_screen.dart';
import 'package:skystream/main.dart' show AppRoot;

import '../webos/overrides/webos_video_player_backend.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Tighter image cache tuned for LG UA82's 2 GB shared RAM.
  PaintingBinding.instance.imageCache
    ..maximumSize = 120
    ..maximumSizeBytes = 32 * 1024 * 1024;

  Widget buildRoot() => AppRoot(
        extraOverrides: [
          webOsMediaBackendFactoryProvider.overrideWithValue(
            () => VideoPlayerWebOsBackend(),
          ),
        ],
      );

  AppUtils.setRestartFunction(() => runApp(buildRoot()));
  runApp(buildRoot());
}
