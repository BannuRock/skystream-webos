/// Real `video_player_webos` implementation of [WebOsMediaBackend].
///
/// Activated by `lib/main_webos.dart` when building with LG's `flutter-webos` SDK
/// after `scripts/apply-webos-overlay.sh` merges `webos/pubspec.webos.yaml`.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:skystream/core/webos/webos_video_player_bridge.dart';
import 'package:skystream/core/webos/webos_video_player_screen.dart';
import 'package:video_player/video_player.dart';

class VideoPlayerWebOsBackend implements WebOsMediaBackend {
  VideoPlayerWebOsBackend({WebOsVideoPlayerBridge? bridge})
      : _bridge = bridge ?? WebOsVideoPlayerBridge();

  final WebOsVideoPlayerBridge _bridge;
  final _stateController = StreamController<WebOsMediaState>.broadcast();
  VideoPlayerController? _controller;
  VoidCallback? _controllerListener;
  bool _disposed = false;

  @override
  Stream<WebOsMediaState> get stateStream => _stateController.stream;

  void _emitState(VideoPlayerController controller) {
    if (_disposed || _stateController.isClosed) return;
    final value = controller.value;
    _stateController.add(
      WebOsMediaState(
        isInitialized: value.isInitialized,
        isPlaying: value.isPlaying,
        isBuffering: value.isBuffering,
        position: value.position,
        duration: value.duration,
        errorDescription:
            value.hasError ? (value.errorDescription ?? 'Unknown video error') : null,
      ),
    );
  }

  @override
  Future<void> open(String playableUrl) async {
    await _disposeController();
    final controller = VideoPlayerController.networkUrl(Uri.parse(playableUrl));
    _controller = controller;
    void listener() => _emitState(controller);
    _controllerListener = listener;
    controller.addListener(listener);

    try {
      await controller.initialize();
      // Per LG docs, setVolume throws `unsupported` on webOS; guard cleanly.
      await _bridge.safeSetVolume(() => controller.setVolume(1.0));
      _emitState(controller);
    } catch (e) {
      await _disposeController();
      rethrow;
    }
  }

  @override
  Future<void> play() async => _controller?.play();

  @override
  Future<void> pause() async => _controller?.pause();

  @override
  Future<void> seekTo(Duration position) async {
    final controller = _controller;
    if (controller == null) return;
    await controller.seekTo(position);
    _emitState(controller);
  }

  @override
  Future<Duration> get position async =>
      _controller?.value.position ?? Duration.zero;

  @override
  Future<Duration> get duration async =>
      _controller?.value.duration ?? Duration.zero;

  Future<void> _disposeController() async {
    final existing = _controller;
    final listener = _controllerListener;
    _controller = null;
    _controllerListener = null;
    if (existing == null) return;
    if (listener != null) {
      existing.removeListener(listener);
    }
    try {
      // Pause before tearing down the controller to reduce the chance of
      // compositor stalls on webOS while a pipeline is still active.
      if (existing.value.isInitialized && existing.value.isPlaying) {
        await existing.pause();
      }
    } catch (_) {}
    await existing.dispose();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _disposeController();
    await _stateController.close();
  }

  @override
  Widget buildVideoSurface({
    WebOsVideoFitMode fitMode = WebOsVideoFitMode.fit,
  }) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final size = controller.value.size;
    final ratio = controller.value.aspectRatio;
    final safeRatio = ratio.isFinite && ratio > 0 ? ratio : 16 / 9;

    switch (fitMode) {
      case WebOsVideoFitMode.fit:
        return Center(
          child: AspectRatio(
            aspectRatio: safeRatio,
            child: VideoPlayer(controller),
          ),
        );
      case WebOsVideoFitMode.zoom:
        final w = size.width > 0 ? size.width : 1920.0;
        final h = size.height > 0 ? size.height : 1080.0;
        return ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: w,
              height: h,
              child: VideoPlayer(controller),
            ),
          ),
        );
      case WebOsVideoFitMode.fill:
        return SizedBox.expand(child: VideoPlayer(controller));
      case WebOsVideoFitMode.ratio16x9:
        return Center(
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: VideoPlayer(controller),
          ),
        );
      case WebOsVideoFitMode.ratio4x3:
        return Center(
          child: AspectRatio(
            aspectRatio: 4 / 3,
            child: VideoPlayer(controller),
          ),
        );
    }
  }
}
