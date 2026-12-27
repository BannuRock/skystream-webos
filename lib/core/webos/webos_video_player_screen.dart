/// LG webOS playback screen designed for `video_player_webos` and Magic Remote /
/// Phone Companion controls.
///
/// Key LG UA82 / webOS 26 design choices:
///   - Resolves opaque `PlayerRouteExtra.videoUrl` tokens via [resolvePlayback]
///     (supporting SkyStream JS, CloudStream `.cs3`, Stremio add-ons, and
///     preloaded stream lists) before handing a playable URL to the backend.
///   - Transparent Scaffold background so the webOS hardware video plane shows
///     through (`"transparent": true` in `webos/meta/appinfo.json`).
///   - Routes every stream with custom HTTP headers (`Referer`, `Origin`,
///     `User-Agent`, `Cookie`) through [LocalProxyService.instance] because
///     `video_player_webos` ignores `httpHeaders`.
///   - Enforces webOS's 5-concurrent-pipeline limit globally via
///     [webOsVideoPlayerBridgeProvider].
///   - Keeps D-pad / Magic Remote focus traversal working properly when controls
///     are visible so users can always navigate to and press Exit, Replay,
///     Play/Pause, Forward, or Next Source.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/phone_companion/application/phone_companion_provider.dart';
import '../../features/phone_companion/domain/companion_models.dart';
import '../../features/player/domain/stream_resolver.dart';
import '../domain/entity/multimedia_item.dart';
import '../services/local_proxy_service.dart';
import 'webos_remote_keys.dart';
import 'webos_video_player_bridge.dart';

/// Immutable playback snapshot emitted by [WebOsMediaBackend.stateStream].
class WebOsMediaState {
  const WebOsMediaState({
    this.isInitialized = false,
    this.isPlaying = false,
    this.isBuffering = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.errorDescription,
  });

  final bool isInitialized;
  final bool isPlaying;
  final bool isBuffering;
  final Duration position;
  final Duration duration;
  final String? errorDescription;

  bool get hasError => errorDescription != null && errorDescription!.isNotEmpty;
}

/// Platform backend interface implemented by `video_player_webos` when building
/// with LG's `flutter-webos` SDK (see `webos/pubspec.webos.yaml`).
abstract class WebOsMediaBackend {
  Stream<WebOsMediaState> get stateStream;
  Future<void> open(String playableUrl);
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<Duration> get position;
  Future<Duration> get duration;
  Future<void> dispose();
  Widget buildVideoSurface();
}

/// Shared pipeline bridge so the 5-pipeline eviction cap spans route opens.
final webOsVideoPlayerBridgeProvider = Provider<WebOsVideoPlayerBridge>(
  (ref) => WebOsVideoPlayerBridge(
    maxConcurrentPipelines: 5,
    proxyBuilder: (url, headers) async {
      await LocalProxyService.instance.startServer();
      return LocalProxyService.instance.getProxyUrl(url, headers: headers);
    },
  ),
);

/// Optional provider overridden inside the `flutter-webos` entrypoint with a
/// `VideoPlayerController.networkUrl`-backed [WebOsMediaBackend].
final webOsMediaBackendFactoryProvider =
    Provider<WebOsMediaBackend Function()?>((ref) => null);

class WebOsVideoPlayerScreen extends ConsumerStatefulWidget {
  const WebOsVideoPlayerScreen({
    super.key,
    required this.item,
    required this.videoUrl,
    this.episode,
    this.headers = const {},
    this.preloadedStreams,
  });

  final MultimediaItem item;
  final String videoUrl;
  final Episode? episode;
  final Map<String, String> headers;
  final List<StreamResult>? preloadedStreams;

  @override
  ConsumerState<WebOsVideoPlayerScreen> createState() =>
      _WebOsVideoPlayerScreenState();
}

class _WebOsVideoPlayerScreenState
    extends ConsumerState<WebOsVideoPlayerScreen> {
  final _rootFocusNode = FocusNode(debugLabel: 'webos-player-root');
  final _topBackFocusNode = FocusNode(debugLabel: 'webos-player-top-back');
  final _replayFocusNode = FocusNode(debugLabel: 'webos-player-replay');
  final _playPauseFocusNode = FocusNode(debugLabel: 'webos-player-play-pause');
  final _forwardFocusNode = FocusNode(debugLabel: 'webos-player-forward');
  final _nextSourceFocusNode = FocusNode(debugLabel: 'webos-player-next-source');
  final _exitFocusNode = FocusNode(debugLabel: 'webos-player-exit');
  final _errorBackFocusNode = FocusNode(debugLabel: 'webos-player-error-back');

  late final WebOsVideoPlayerBridge _bridge;
  WebOsMediaBackend? _backend;
  StreamSubscription<WebOsMediaState>? _stateSub;
  StreamSubscription<CompanionRemoteKey>? _companionSub;
  Timer? _hideControlsTimer;
  Timer? _positionPollTimer;

  List<StreamResult> _candidates = const [];
  int _streamIndex = 0;
  bool _loading = true;
  bool _resolving = true;
  bool _playing = false;
  bool _buffering = false;
  bool _controlsVisible = true;
  bool _usedProxy = false;
  bool _disposed = false;
  int _openGeneration = 0;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String _pipelineId = '';

  List<FocusNode> get _controlNodes => [
        _topBackFocusNode,
        _replayFocusNode,
        _playPauseFocusNode,
        _forwardFocusNode,
        if (_candidates.length > 1) _nextSourceFocusNode,
        _exitFocusNode,
      ];

  bool get _hasControlFocus => _controlNodes.any((n) => n.hasFocus);

  @override
  void initState() {
    super.initState();
    _bridge = ref.read(webOsVideoPlayerBridgeProvider);
    _pipelineId = 'webos_${DateTime.now().microsecondsSinceEpoch}';
    _companionSub = ref
        .read(phoneCompanionShortcutsProvider)
        .stream
        .listen(_handleShortcut);
    unawaited(_resolveAndPlay());
  }

  Future<void> _resolveAndPlay() async {
    final generation = ++_openGeneration;
    setState(() {
      _loading = true;
      _resolving = true;
      _error = null;
    });

    try {
      final resolved = await _resolveStreams();
      if (!mounted || _disposed || generation != _openGeneration) return;
      _candidates = resolved.streams;
      _streamIndex = resolved.index;
      await _openCandidate(_streamIndex, generation: generation);
    } on StreamResolutionException catch (e) {
      if (!mounted || _disposed || generation != _openGeneration) return;
      if (e.failure == StreamResolutionFailure.extensionScreen) {
        _exitPlayer();
        return;
      }
      _setError(e.message);
    } catch (e) {
      if (!mounted || _disposed || generation != _openGeneration) return;
      _setError('Could not load stream: $e');
    }
  }

  Future<ResolvedPlayback> _resolveStreams() async {
    final preloaded = widget.preloadedStreams;
    final hasExplicitHeaders = widget.headers.isNotEmpty;
    try {
      return await resolvePlayback(
        read: ref.read,
        item: widget.item,
        videoUrl: widget.videoUrl,
        preloadedStreams: preloaded,
        probeCandidates: 1,
        isCancelled: () => !mounted || _disposed,
      );
    } on StreamResolutionException catch (e) {
      // Allow direct http(s) URLs (e.g. Developer Options / manual test routes)
      // when no provider is selected.
      final uri = Uri.tryParse(widget.videoUrl.trim());
      final isDirectHttp =
          uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
      if (e.failure == StreamResolutionFailure.noProvider &&
          isDirectHttp &&
          (preloaded == null || preloaded.isEmpty)) {
        return ResolvedPlayback(
          streams: [
            StreamResult(
              url: widget.videoUrl.trim(),
              source: 'Direct',
              providerName: widget.item.provider ?? 'Direct',
              headers: hasExplicitHeaders ? widget.headers : null,
            ),
          ],
          index: 0,
        );
      }
      rethrow;
    }
  }

  Future<void> _openCandidate(int index, {required int generation}) async {
    if (index < 0 || index >= _candidates.length) {
      _setError('No playable stream available.');
      return;
    }

    final stream = _candidates[index];
    final uri = Uri.tryParse(stream.url.trim());
    if (uri == null ||
        !(uri.scheme == 'http' ||
            uri.scheme == 'https' ||
            uri.scheme == 'file')) {
      if (index + 1 < _candidates.length) {
        _streamIndex = index + 1;
        await _openCandidate(_streamIndex, generation: generation);
        return;
      }
      _setError('Unsupported stream URL: ${stream.url}');
      return;
    }

    await _teardownBackend();
    if (!mounted || _disposed || generation != _openGeneration) return;

    setState(() {
      _streamIndex = index;
      _resolving = false;
      _loading = true;
      _error = null;
      _position = Duration.zero;
      _duration = Duration.zero;
      _playing = false;
      _buffering = true;
    });

    final mergedHeaders = <String, String>{
      ...playbackHeaders(stream),
      ...widget.headers,
    };

    try {
      final resolvedUrl = await _bridge.resolvePlayableUrl(
        stream.url.trim(),
        headers: mergedHeaders,
      );
      if (!mounted || _disposed || generation != _openGeneration) return;
      _usedProxy = resolvedUrl.usedHeaderProxy;
      _bridge.registerPipeline(_pipelineId);

      final factory = ref.read(webOsMediaBackendFactoryProvider);
      if (factory == null) {
        _setError(
          'webOS video backend not registered. '
          'Build with flutter-webos and merge webos/pubspec.webos.yaml '
          'to bind video_player_webos.',
        );
        return;
      }

      final backend = factory();
      if (!mounted || _disposed || generation != _openGeneration) {
        await backend.dispose();
        return;
      }
      _backend = backend;
      _stateSub = backend.stateStream.listen(_onBackendState);

      await backend.open(resolvedUrl.playableUrl);
      if (!mounted || _disposed || generation != _openGeneration) {
        await _teardownBackend();
        return;
      }
      await backend.play();
      final dur = await backend.duration;
      if (!mounted || _disposed || generation != _openGeneration) {
        await _teardownBackend();
        return;
      }

      setState(() {
        _loading = false;
        _buffering = false;
        _playing = true;
        _duration = dur;
        _controlsVisible = true;
      });
      _startPositionPolling();
      _focusPlayPause();
      _scheduleHideControls();
    } catch (e) {
      if (!mounted || _disposed || generation != _openGeneration) return;
      await _teardownBackend();
      // Auto-advance to the next candidate on open failure (up to the end).
      if (index + 1 < _candidates.length) {
        await _openCandidate(index + 1, generation: generation);
        return;
      }
      _setError('Playback error: $e');
    }
  }

  void _onBackendState(WebOsMediaState state) {
    if (!mounted || _disposed) return;
    if (state.hasError) {
      unawaited(_handleRuntimeError(state.errorDescription!));
      return;
    }
    setState(() {
      _playing = state.isPlaying;
      _buffering = state.isBuffering;
      _position = state.position;
      if (state.duration > Duration.zero) {
        _duration = state.duration;
      }
      if (state.isInitialized && _loading) {
        _loading = false;
      }
    });
  }

  Future<void> _handleRuntimeError(String message) async {
    final generation = _openGeneration;
    await _teardownBackend();
    if (!mounted || _disposed || generation != _openGeneration) return;
    if (_streamIndex + 1 < _candidates.length) {
      await _openCandidate(_streamIndex + 1, generation: generation);
      return;
    }
    _setError('Playback error: $message');
  }

  void _startPositionPolling() {
    _positionPollTimer?.cancel();
    _positionPollTimer = Timer.periodic(
      const Duration(milliseconds: 750),
      (_) async {
        final backend = _backend;
        if (!mounted || _disposed || backend == null || !_playing) return;
        try {
          final pos = await backend.position;
          final dur = await backend.duration;
          if (!mounted || _disposed) return;
          if (pos != _position || (dur > Duration.zero && dur != _duration)) {
            setState(() {
              _position = pos;
              if (dur > Duration.zero) _duration = dur;
            });
          }
        } catch (_) {}
      },
    );
  }

  void _setError(String message) {
    if (!mounted || _disposed) return;
    setState(() {
      _loading = false;
      _resolving = false;
      _buffering = false;
      _playing = false;
      _error = message;
      _controlsVisible = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _errorBackFocusNode.canRequestFocus) {
        _errorBackFocusNode.requestFocus();
      }
    });
  }

  void _focusPlayPause() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _controlsVisible && _playPauseFocusNode.canRequestFocus) {
        _playPauseFocusNode.requestFocus();
      }
    });
  }

  void _exitPlayer() {
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  void _handleShortcut(CompanionRemoteKey key) {
    switch (key) {
      case CompanionRemoteKey.back:
        _exitPlayer();
      case CompanionRemoteKey.playPause:
        _showControlsTemporarily();
        unawaited(_togglePlayPause());
      case CompanionRemoteKey.seekBack:
        _showControlsTemporarily();
        unawaited(_seekBy(const Duration(seconds: -10)));
      case CompanionRemoteKey.seekForward:
        _showControlsTemporarily();
        unawaited(_seekBy(const Duration(seconds: 10)));
      case CompanionRemoteKey.up:
      case CompanionRemoteKey.down:
        if (!_controlsVisible) {
          _showControlsTemporarily(focusPlayPause: true);
        }
      case CompanionRemoteKey.info:
        _showControlsTemporarily(focusPlayPause: true);
      default:
        break;
    }
  }

  Future<void> _switchToNextSource() async {
    if (_candidates.length <= 1) return;
    final next = (_streamIndex + 1) % _candidates.length;
    final generation = ++_openGeneration;
    await _openCandidate(next, generation: generation);
  }

  Future<void> _togglePlayPause() async {
    final backend = _backend;
    if (backend == null) return;
    if (_playing) {
      await backend.pause();
    } else {
      await backend.play();
    }
    if (mounted) {
      setState(() => _playing = !_playing);
      if (_playing) _scheduleHideControls();
    }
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

  void _showControlsTemporarily({bool focusPlayPause = false}) {
    if (!mounted) return;
    final wasHidden = !_controlsVisible;
    setState(() => _controlsVisible = true);
    if (focusPlayPause || wasHidden) _focusPlayPause();
    _scheduleHideControls();
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 6), () {
      if (mounted && _playing && _error == null) {
        setState(() => _controlsVisible = false);
        if (_rootFocusNode.canRequestFocus) _rootFocusNode.requestFocus();
      }
    });
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final mapped = WebOsRemoteKeys.fromLogicalKey(event.logicalKey);
    if (mapped == CompanionRemoteKey.back) {
      _exitPlayer();
      return KeyEventResult.handled;
    }

    // Dedicated transport keys always act immediately.
    if (mapped == CompanionRemoteKey.playPause &&
        event.logicalKey != LogicalKeyboardKey.select &&
        event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter &&
        event.logicalKey != LogicalKeyboardKey.space) {
      _handleShortcut(mapped!);
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.seekBack ||
        mapped == CompanionRemoteKey.seekForward ||
        mapped == CompanionRemoteKey.info) {
      _handleShortcut(mapped!);
      return KeyEventResult.handled;
    }

    if (_error != null) {
      return KeyEventResult.ignored;
    }

    // When controls are visible, let D-pad arrows move focus across buttons
    // (Replay, Play/Pause, Forward, Next Source, Exit) and let OK/Enter press
    // the focused button instead of hijacking it for play/pause.
    if (_controlsVisible) {
      _scheduleHideControls();
      if (mapped == CompanionRemoteKey.ok) {
        if (_hasControlFocus) {
          return KeyEventResult.ignored;
        }
        _handleShortcut(CompanionRemoteKey.playPause);
        return KeyEventResult.handled;
      }
      if (mapped == CompanionRemoteKey.left ||
          mapped == CompanionRemoteKey.right ||
          mapped == CompanionRemoteKey.up ||
          mapped == CompanionRemoteKey.down) {
        if (!_hasControlFocus) {
          _focusPlayPause();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      return KeyEventResult.ignored;
    }

    // When controls are hidden, remote shortcuts act directly on playback.
    if (mapped == CompanionRemoteKey.ok) {
      _handleShortcut(CompanionRemoteKey.playPause);
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.left) {
      _handleShortcut(CompanionRemoteKey.seekBack);
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.right) {
      _handleShortcut(CompanionRemoteKey.seekForward);
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.up || mapped == CompanionRemoteKey.down) {
      _showControlsTemporarily(focusPlayPause: true);
      return KeyEventResult.handled;
    }

    _showControlsTemporarily(focusPlayPause: true);
    return KeyEventResult.ignored;
  }

  Future<void> _teardownBackend() async {
    _positionPollTimer?.cancel();
    _positionPollTimer = null;
    final sub = _stateSub;
    _stateSub = null;
    if (sub != null) {
      await sub.cancel();
    }
    final backend = _backend;
    _backend = null;
    _bridge.releasePipeline(_pipelineId);
    if (backend != null) {
      await backend.dispose();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _openGeneration++;
    _hideControlsTimer?.cancel();
    _positionPollTimer?.cancel();
    unawaited(_companionSub?.cancel());
    unawaited(_teardownBackend());
    _rootFocusNode.dispose();
    _topBackFocusNode.dispose();
    _replayFocusNode.dispose();
    _playPauseFocusNode.dispose();
    _forwardFocusNode.dispose();
    _nextSourceFocusNode.dispose();
    _exitFocusNode.dispose();
    _errorBackFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.episode?.name.isNotEmpty == true
        ? '${widget.item.title} — ${widget.episode!.name}'
        : widget.item.title;
    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final activeStream =
        _streamIndex < _candidates.length ? _candidates[_streamIndex] : null;

    return PopScope(
      canPop: true,
      child: Focus(
        focusNode: _rootFocusNode,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => _showControlsTemporarily(focusPlayPause: false),
          child: Scaffold(
            // Must stay transparent so LG webOS hardware video plane renders underneath.
            backgroundColor: Colors.transparent,
            body: FocusTraversalGroup(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_backend != null && _error == null)
                    _backend!.buildVideoSurface()
                  else if (_loading || _error != null)
                    const ColoredBox(color: Color(0xFF0B0D12)),
                  if (_loading || _buffering)
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          if (_resolving) ...[
                            const SizedBox(height: 14),
                            const Text(
                              'Resolving stream...',
                              style: TextStyle(color: Colors.white70, fontSize: 14),
                            ),
                          ],
                        ],
                      ),
                    ),
                  if (_controlsVisible && _error == null)
                    Positioned(
                      top: 20,
                      left: 24,
                      child: IconButton.filledTonal(
                        focusNode: _topBackFocusNode,
                        onPressed: _exitPlayer,
                        icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0x99000000),
                        ),
                      ),
                    ),
                  if (_error != null)
                    Center(
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 640),
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: const Color(0xE6151922),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.tv_off_rounded,
                                color: Colors.amber, size: 40),
                            const SizedBox(height: 12),
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 18),
                            Wrap(
                              spacing: 12,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton(
                                  focusNode: _errorBackFocusNode,
                                  onPressed: _exitPlayer,
                                  child: const Text('Back'),
                                ),
                                OutlinedButton(
                                  onPressed: () => unawaited(_resolveAndPlay()),
                                  child: const Text('Retry'),
                                ),
                                if (_candidates.length > 1)
                                  OutlinedButton(
                                    onPressed: () =>
                                        unawaited(_switchToNextSource()),
                                    child: Text(
                                      'Next Source (${_streamIndex + 1}/${_candidates.length})',
                                    ),
                                  ),
                              ],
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: 36,
                          vertical: 24,
                        ),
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
                              [
                                '${_formatDuration(_position)} / ${_formatDuration(_duration)}',
                                if (activeStream != null) activeStream.source,
                                if (_candidates.length > 1)
                                  'Source ${_streamIndex + 1}/${_candidates.length}',
                                if (_usedProxy) 'Header Proxy',
                              ].join('  •  '),
                              style: const TextStyle(
                                color: Color(0xFFCBD5E1),
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 10),
                            LinearProgressIndicator(
                              value: _duration > Duration.zero ? progress : null,
                              minHeight: 4,
                              backgroundColor: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                IconButton(
                                  focusNode: _replayFocusNode,
                                  onPressed: () => _handleShortcut(
                                    CompanionRemoteKey.seekBack,
                                  ),
                                  icon: const Icon(
                                    Icons.replay_10_rounded,
                                    color: Colors.white,
                                    size: 32,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                IconButton(
                                  focusNode: _playPauseFocusNode,
                                  onPressed: () => _handleShortcut(
                                    CompanionRemoteKey.playPause,
                                  ),
                                  icon: Icon(
                                    _playing
                                        ? Icons.pause_circle_filled_rounded
                                        : Icons.play_circle_filled_rounded,
                                    color: Colors.white,
                                    size: 46,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                IconButton(
                                  focusNode: _forwardFocusNode,
                                  onPressed: () => _handleShortcut(
                                    CompanionRemoteKey.seekForward,
                                  ),
                                  icon: const Icon(
                                    Icons.forward_10_rounded,
                                    color: Colors.white,
                                    size: 32,
                                  ),
                                ),
                                if (_candidates.length > 1) ...[
                                  const SizedBox(width: 12),
                                  TextButton.icon(
                                    focusNode: _nextSourceFocusNode,
                                    onPressed: () =>
                                        unawaited(_switchToNextSource()),
                                    icon: const Icon(
                                      Icons.skip_next_rounded,
                                      color: Colors.white,
                                    ),
                                    label: Text(
                                      'Source ${_streamIndex + 1}/${_candidates.length}',
                                      style: const TextStyle(color: Colors.white),
                                    ),
                                  ),
                                ],
                                const Spacer(),
                                TextButton.icon(
                                  focusNode: _exitFocusNode,
                                  onPressed: _exitPlayer,
                                  icon: const Icon(
                                    Icons.arrow_back_rounded,
                                    color: Colors.white,
                                  ),
                                  label: const Text(
                                    'Exit',
                                    style: TextStyle(color: Colors.white),
                                  ),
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
          ),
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
