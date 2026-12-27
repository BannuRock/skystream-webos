/// Dedicated LG webOS 26 (UA82) entrypoint binding `video_player_webos`
/// via `webOsMediaBackendFactoryProvider`.
///
/// Build with:
///   flutter-webos build webos --release --target lib/main_webos.dart --dart-define=WEBOS=true
library;

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:skystream/core/network/clearance/clearance_images.dart';
import 'package:skystream/core/utils/app_utils.dart';
import 'package:skystream/core/webos/webos_video_player_screen.dart';
import 'package:skystream/core/widgets/app_error_boundary.dart';
import 'package:skystream/main.dart' show AppRoot;

import 'core/webos/webos_video_player_backend.dart';

void main() {
  installGlobalErrorHandlers();
  WidgetsFlutterBinding.ensureInitialized();

  // Tighter image cache tuned for LG UA82's 2 GB shared RAM.
  PaintingBinding.instance.imageCache
    ..maximumSize = 120
    ..maximumSizeBytes = 32 * 1024 * 1024;

  // Posters from bot-check-protected sites carry their plugin's clearance.
  installClearanceImageCache();

  if (kReleaseMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }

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
