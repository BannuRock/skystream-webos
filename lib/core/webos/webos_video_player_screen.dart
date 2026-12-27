/// LG webOS playback screen designed for `video_player_webos` and Magic Remote /
/// Phone Companion controls.
///
/// Key LG UA82 / webOS 26 design choices:
///   - Transparent Scaffold background so the webOS hardware video plane shows through
///     (`"transparent": true` in `webos/appinfo.json`).
///   - Routes every stream with custom HTTP headers (`Referer`, `Origin`, `User-Agent`,
///     `Cookie`) through [LocalProxyService.instance] because `video_player_webos`
///     ignores `httpHeaders`.
///   - Enforces webOS's 5-concurrent-pipeline limit via [WebOsVideoPlayerBridge].
///   - Accepts playback shortcuts from both the LG Magic Remote ([WebOsRemoteKeys])
///     and the QR Phone Helper ([phoneCompanionShortcutsProvider]).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/phone_companion/application/phone_companion_provider.dart';
import '../../features/phone_companion/domain/companion_models.dart';
import '../domain/entity/multimedia_item.dart';
import '../services/local_proxy_service.dart';
import 'webos_remote_keys.dart';
import 'webos_video_player_bridge.dart';

/// Platform backend interface implemented by `video_player_webos` when building
/// with LG's `flutter-webos` SDK (see `webos/pubspec.webos.yaml`).
abstract class WebOsMediaBackend {
  Future<void> open(String playableUrl);
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<Duration> get position;
  Future<Duration> get duration;
  Future<void> dispose();
  Widget buildVideoSurface();
}

/// Optional provider overridden inside the `flutter-webos` entrypoint with a
/// `VideoPlayerController.networkUrl`-backed [WebOsMediaBackend].
final webOsMediaBackendFactoryProvider = Provider<WebOsMediaBackend Function()?>((ref) => null);

class WebOsVideoPlayerScreen extends ConsumerStatefulWidget {
  const WebOsVideoPlayerScreen({
    super.key,
    required this.item,
    required this.videoUrl,
    this.episode,
    this.headers = const {},
  });

  final MultimediaItem item;
  final String videoUrl;
  final Episode? episode;
  final Map<String, String> headers;

  @override
  ConsumerState<WebOsVideoPlayerScreen> createState() => _WebOsVideoPlayerScreenState();
}

class _WebOsVideoPlayerScreenState extends ConsumerState<WebOsVideoPlayerScreen> {
  final _bridge = WebOsVideoPlayerBridge(
    maxConcurrentPipelines: 5,
    proxyBuilder: (url, headers) async {
      await LocalProxyService.instance.startServer();
      return LocalProxyService.instance.getProxyUrl(url, headers: headers);
    },
  );

  WebOsMediaBackend? _backend;
  StreamSubscription<CompanionRemoteKey>? _companionSub;
  Timer? _hideControlsTimer;

  bool _loading = true;
  bool _playing = false;
  bool _controlsVisible = true;
  bool _usedProxy = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String _pipelineId = '';

  @override
  void initState() {
    super.initState();
    _pipelineId = 'webos_${DateTime.now().microsecondsSinceEpoch}';
    _companionSub = ref.read(phoneCompanionShortcutsProvider).stream.listen(_handleShortcut);
    unawaited(_startPlayback());
  }

  Future<void> _startPlayback() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final resolved = await _bridge.resolvePlayableUrl(
        widget.videoUrl,
        headers: widget.headers,
      );
      _usedProxy = resolved.usedHeaderProxy;
      _bridge.registerPipeline(_pipelineId);

      final factory = ref.read(webOsMediaBackendFactoryProvider);
      if (factory == null) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = 'webOS video backend not registered. '
                'Build with flutter-webos and merge webos/pubspec.webos.yaml '
                'to bind video_player_webos.';
          });
        }
        return;
      }

      final backend = factory();
      _backend = backend;
      await backend.open(resolved.playableUrl);
      await backend.play();
      final dur = await backend.duration;

      if (!mounted) return;
      setState(() {
        _loading = false;
        _playing = true;
        _duration = dur;
      });
      _scheduleHideControls();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Playback error: $e';
      });
    }
  }

  void _handleShortcut(CompanionRemoteKey key) {
    _showControlsTemporarily();
    switch (key) {
      case CompanionRemoteKey.playPause:
        unawaited(_togglePlayPause());
      case CompanionRemoteKey.seekBack:
        unawaited(_seekBy(const Duration(seconds: -10)));
      case CompanionRemoteKey.seekForward:
        unawaited(_seekBy(const Duration(seconds: 10)));
      case CompanionRemoteKey.back:
        if (mounted) Navigator.of(context).maybePop();
      default:
        break;
    }
  }

  Future<void> _togglePlayPause() async {
    final backend = _backend;
    if (backend == null) return;
    if (_playing) {
      await backend.pause();
    } else {
      await backend.play();
    }
    if (mounted) setState(() => _playing = !_playing);
  }

  Future<void> _seekBy(Duration delta) async {
    final backend = _backend;
    if (backend == null) return;
    final current = await backend.position;
    var next = current + delta;
    if (next < Duration.zero) next = Duration.zero;
    if (_duration > Duration.zero && next > _duration) next = _duration;
    await backend.seekTo(next);
    if (mounted) setState(() => _position = next);
  }

  void _showControlsTemporarily() {
    if (!mounted) return;
    setState(() => _controlsVisible = true);
    _scheduleHideControls();
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _playing) setState(() => _controlsVisible = false);
    });
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    unawaited(_companionSub?.cancel());
    _bridge.releasePipeline(_pipelineId);
    unawaited(_backend?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.episode?.name.isNotEmpty == true
        ? '${widget.item.title} — ${widget.episode!.name}'
        : widget.item.title;

    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final mapped = WebOsRemoteKeys.toRemoteKey(event.logicalKey.keyId);
        if (mapped != null) {
          _handleShortcut(mapped);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.space ||
            event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter) {
          _handleShortcut(CompanionRemoteKey.playPause);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _handleShortcut(CompanionRemoteKey.seekBack);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _handleShortcut(CompanionRemoteKey.seekForward);
          return KeyEventResult.handled;
        }
        _showControlsTemporarily();
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        // Must stay transparent so LG webOS hardware video plane renders underneath.
        backgroundColor: Colors.transparent,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (_backend != null) _backend!.buildVideoSurface() else const ColoredBox(color: Colors.black),
            if (_loading)
              const Center(child: CircularProgressIndicator()),
            if (_error != null)
              Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 620),
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: const Color(0xE6151922),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.tv_off_rounded, color: Colors.amber, size: 40),
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        child: const Text('Back'),
                      ),
                    ],
                  ),
                ),
              ),
            if (_controlsVisible && _error == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 24),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0xDD000000)],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${_formatDuration(_position)} / ${_formatDuration(_duration)}'
                        '${_usedProxy ? "  •  Header Proxy" : ""}',
                        style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          IconButton(
                            onPressed: () => _handleShortcut(CompanionRemoteKey.seekBack),
                            icon: const Icon(Icons.replay_10_rounded, color: Colors.white, size: 32),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: () => _handleShortcut(CompanionRemoteKey.playPause),
                            icon: Icon(
                              _playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded,
                              color: Colors.white,
                              size: 46,
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: () => _handleShortcut(CompanionRemoteKey.seekForward),
                            icon: const Icon(Icons.forward_10_rounded, color: Colors.white, size: 32),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                            label: const Text('Exit', style: TextStyle(color: Colors.white)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _formatDuration(Duration d) {
    final total = d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }
}
