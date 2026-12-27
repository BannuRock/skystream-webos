/// Real `video_player_webos` implementation of [WebOsMediaBackend].
///
/// Kept under `webos/overrides/` so desktop/Android/iOS builds stay completely
/// unaffected until `scripts/apply-webos-overlay.sh` merges `webos/pubspec.webos.yaml`.
library;

import 'package:flutter/widgets.dart';
import 'package:skystream/core/webos/webos_video_player_bridge.dart';
import 'package:skystream/core/webos/webos_video_player_screen.dart';
import 'package:video_player/video_player.dart';

class VideoPlayerWebOsBackend implements WebOsMediaBackend {
  VideoPlayerWebOsBackend({WebOsVideoPlayerBridge? bridge})
      : _bridge = bridge ?? WebOsVideoPlayerBridge();

  final WebOsVideoPlayerBridge _bridge;
  VideoPlayerController? _controller;

  @override
  Future<void> open(String playableUrl) async {
    await dispose();
    final controller = VideoPlayerController.networkUrl(Uri.parse(playableUrl));
    _controller = controller;
    await controller.initialize();
    // Per LG docs, setVolume throws `unsupported` on webOS; guard cleanly.
    await _bridge.safeSetVolume(() => controller.setVolume(1.0));
  }

  @override
  Future<void> play() async => _controller?.play();

  @override
  Future<void> pause() async => _controller?.pause();

  @override
  Future<void> seekTo(Duration position) async => _controller?.seekTo(position);

  @override
  Future<Duration> get position async => _controller?.value.position ?? Duration.zero;

  @override
  Future<Duration> get duration async => _controller?.value.duration ?? Duration.zero;

  @override
  Future<void> dispose() async {
    final existing = _controller;
    _controller = null;
    if (existing != null) {
      await existing.dispose();
    }
  }

  @override
  Widget buildVideoSurface() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    return Center(
      child: AspectRatio(
        aspectRatio: controller.value.aspectRatio == 0 ? 16 / 9 : controller.value.aspectRatio,
        child: VideoPlayer(controller),
      ),
    );
  }
}
