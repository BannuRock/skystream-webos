/// Playback bridge for LG `video_player_webos` constraints.
///
/// Documented `lg-flutter-webos/plugins/packages/video_player` limitations handled here:
///   1. `httpHeaders` is NOT supported on webOS -> streams with custom headers MUST be
///      proxied through SkyStream's local loopback HTTP proxy (`LocalProxyService`).
///   2. Up to 5 concurrent media pipelines -> always evict/dispose older controllers.
///   3. `setVolume` throws `unsupported` -> gracefully ignored in favor of TV volume keys.
///   4. Requires `"transparent": true` in `webos/appinfo.json` so the video plane shows through.
library;

typedef LoopbackProxyBuilder = Future<String> Function(
  String url,
  Map<String, String> headers,
);

class WebOsStreamRequest {
  const WebOsStreamRequest({
    required this.playableUrl,
    required this.usedHeaderProxy,
  });

  final String playableUrl;
  final bool usedHeaderProxy;
}

class WebOsVideoPlayerBridge {
  WebOsVideoPlayerBridge({
    this.maxConcurrentPipelines = 5,
    this.proxyBuilder,
  });

  final int maxConcurrentPipelines;
  final LoopbackProxyBuilder? proxyBuilder;
  final _activeIds = <String>[];

  int get activePipelineCount => _activeIds.length;

  /// Returns a webOS-safe URL, automatically routing through [proxyBuilder] when custom
  /// headers (`Referer`, `Origin`, `User-Agent`, `Cookie`, etc.) are present.
  Future<WebOsStreamRequest> resolvePlayableUrl(
    String rawUrl, {
    Map<String, String> headers = const {},
  }) async {
    final cleaned = <String, String>{};
    headers.forEach((k, v) {
      if (k.trim().isNotEmpty && v.trim().isNotEmpty) cleaned[k] = v;
    });

    if (cleaned.isEmpty || proxyBuilder == null) {
      return WebOsStreamRequest(playableUrl: rawUrl, usedHeaderProxy: false);
    }

    final proxied = await proxyBuilder!(rawUrl, cleaned);
    return WebOsStreamRequest(playableUrl: proxied, usedHeaderProxy: true);
  }

  /// Registers a pipeline ID and returns any evicted IDs that must be disposed BEFORE
  /// opening the new `VideoPlayerController` on webOS.
  List<String> registerPipeline(String id) {
    _activeIds.remove(id);
    _activeIds.add(id);
    final evicted = <String>[];
    while (_activeIds.length > maxConcurrentPipelines) {
      evicted.add(_activeIds.removeAt(0));
    }
    return evicted;
  }

  void releasePipeline(String id) {
    _activeIds.remove(id);
  }

  /// Guards `VideoPlayerController.setVolume` on webOS, where per-player volume is unsupported.
  Future<bool> safeSetVolume(Future<void> Function() applyVolume) async {
    try {
      await applyVolume();
      return true;
    } catch (e) {
      if (e.toString().toLowerCase().contains('unsupported')) return false;
      rethrow;
    }
  }
}
