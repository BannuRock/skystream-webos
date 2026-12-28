/// LG webOS playback screen designed for `video_player_webos` and Magic Remote /
/// Phone Companion controls.
///
/// Key LG UA82 / webOS 26 features:
///   - Resolves opaque `PlayerRouteExtra.videoUrl` tokens via [resolvePlayback]
///     before handing a playable URL to the backend.
///   - Transparent Scaffold background so the webOS hardware video plane shows
///     through (`"transparent": true` in `webos/meta/appinfo.json`).
///   - Routes streams with custom HTTP headers (`Referer`, `Origin`,
///     `User-Agent`, `Cookie`) through [LocalProxyService.instance].
///   - Supports `magnet:` / `.torrent` streams via bundled `TorrServer`
///     ([TorrentService], tuned for 2 GB RAM with 64 MB cache / 95% read-ahead).
///   - Provides TV D-pad-friendly **Sources** picker, **Quality** picker (HLS),
///     **Audio** picker (HLS renditions / status note), **Subtitles** picker
///     with live SRT/VTT/ASS overlay, **Fit / Zoom / Fill / 16:9 / 4:3** modes,
///     and an interactive focusable **Seek Bar**.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/phone_companion/application/phone_companion_provider.dart';
import '../../features/phone_companion/domain/companion_models.dart';
import '../../features/player/domain/stream_resolver.dart';
import '../../features/player/domain/subtitle_cues.dart';
import '../domain/entity/multimedia_item.dart';
import '../models/torrent_status.dart';
import '../network/dio_client_provider.dart';
import '../services/local_proxy_service.dart';
import '../services/torrent_service.dart';
import 'webos_hls_parser.dart';
import 'webos_remote_keys.dart';
import 'webos_video_player_bridge.dart';

/// Video scaling / aspect ratio modes for LG webOS playback.
enum WebOsVideoFitMode {
  fit('Fit'),
  zoom('Zoom'),
  fill('Fill'),
  ratio16x9('16:9'),
  ratio4x3('4:3');

  const WebOsVideoFitMode(this.label);
  final String label;
}

/// Subtitle text size presets drawn over the video plane.
enum WebOsSubtitleSize {
  small('Small', 22.0),
  normal('Normal', 28.0),
  large('Large', 36.0);

  const WebOsSubtitleSize(this.label, this.fontSize);
  final String label;
  final double fontSize;
}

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
  Widget buildVideoSurface({
    WebOsVideoFitMode fitMode = WebOsVideoFitMode.fit,
  });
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
  static const int _maxAutoFailovers = 3;
  static const int _torrentCacheMb = 64;
  static const int _torrentReadAheadPercent = 95;

  final _rootFocusNode = FocusNode(debugLabel: 'webos-player-root');
  final _topBackFocusNode = FocusNode(debugLabel: 'webos-player-top-back');
  final _seekFocusNode = FocusNode(debugLabel: 'webos-player-seek');
  final _replayFocusNode = FocusNode(debugLabel: 'webos-player-replay');
  final _playPauseFocusNode = FocusNode(debugLabel: 'webos-player-play-pause');
  final _forwardFocusNode = FocusNode(debugLabel: 'webos-player-forward');
  final _sourcesFocusNode = FocusNode(debugLabel: 'webos-player-sources');
  final _qualityFocusNode = FocusNode(debugLabel: 'webos-player-quality');
  final _audioFocusNode = FocusNode(debugLabel: 'webos-player-audio');
  final _subtitlesFocusNode = FocusNode(debugLabel: 'webos-player-subtitles');
  final _fitFocusNode = FocusNode(debugLabel: 'webos-player-fit');
  final _exitFocusNode = FocusNode(debugLabel: 'webos-player-exit');
  final _errorBackFocusNode = FocusNode(debugLabel: 'webos-player-error-back');

  late final WebOsVideoPlayerBridge _bridge;
  WebOsMediaBackend? _backend;
  StreamSubscription<WebOsMediaState>? _stateSub;
  StreamSubscription<CompanionRemoteKey>? _companionSub;
  Timer? _hideControlsTimer;
  Timer? _positionPollTimer;
  Timer? _torrentPollTimer;
  bool _sheetOpen = false;

  List<StreamResult> _candidates = const [];
  final Set<int> _failedIndices = <int>{};
  int _streamIndex = 0;
  int _autoFailoverAttempts = 0;

  bool _loading = true;
  String _loadingMessage = 'Resolving stream...';
  bool _playing = false;
  bool _buffering = false;
  bool _controlsVisible = true;
  bool _usedProxy = false;
  bool _usedTorrent = false;
  bool _disposed = false;
  int _openGeneration = 0;
  String? _error;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _scrubPreview;
  String _pipelineId = '';
  TorrentStatus? _torrentStatus;

  // HLS quality / audio metadata for the currently active stream.
  WebOsHlsMasterInfo _hlsInfo = const WebOsHlsMasterInfo();
  WebOsHlsVariant? _selectedVariant;
  WebOsHlsAudioTrack? _selectedAudio;

  // Aspect ratio / fit mode.
  WebOsVideoFitMode _fitMode = WebOsVideoFitMode.fit;

  // Sidecar subtitle state.
  SubtitleFile? _activeSubtitle;
  SubtitleTimeline? _subtitleTimeline;
  bool _loadingSubtitle = false;
  WebOsSubtitleSize _subtitleSize = WebOsSubtitleSize.normal;

  List<FocusNode> get _bottomRowNodes => [
        _replayFocusNode,
        _playPauseFocusNode,
        _forwardFocusNode,
        if (_candidates.isNotEmpty) _sourcesFocusNode,
        _qualityFocusNode,
        _audioFocusNode,
        _subtitlesFocusNode,
        _fitFocusNode,
        _exitFocusNode,
      ];

  List<FocusNode> get _controlNodes => [
        _topBackFocusNode,
        _seekFocusNode,
        ..._bottomRowNodes,
      ];

  bool get _hasControlFocus => _controlNodes.any((n) => n.hasFocus);

  StreamResult? get _activeStream =>
      _streamIndex >= 0 && _streamIndex < _candidates.length
          ? _candidates[_streamIndex]
          : null;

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
    _failedIndices.clear();
    _autoFailoverAttempts = 0;
    setState(() {
      _loading = true;
      _loadingMessage = 'Resolving stream...';
      _error = null;
    });

    try {
      final resolved = await _resolveStreams();
      if (!mounted || _disposed || generation != _openGeneration) return;
      _candidates = resolved.streams;
      _streamIndex = resolved.index;
      // Prefer the first non-torrent source automatically if available when
      // TorrServer might be slower or absent on a low-RAM TV.
      await _openCandidate(
        _streamIndex,
        generation: generation,
        isUserSelection: false,
      );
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

  Future<void> _openCandidate(
    int index, {
    required int generation,
    bool isUserSelection = true,
    String? overrideUrl,
    Duration? resumeAt,
    bool resetTrackChoices = true,
  }) async {
    if (index < 0 || index >= _candidates.length) {
      _setError('No playable stream available.');
      return;
    }

    if (isUserSelection) {
      _autoFailoverAttempts = 0;
    }

    final stream = _candidates[index];
    final targetRawUrl = (overrideUrl ?? stream.url).trim();
    final isTorrent = isTorrentStreamUrl(targetRawUrl);

    await _teardownBackend();
    if (!mounted || _disposed || generation != _openGeneration) return;

    if (!isTorrent && _usedTorrent) {
      unawaited(_stopTorrentEngine());
    }

    setState(() {
      _streamIndex = index;
      _loading = true;
      _loadingMessage =
          isTorrent ? 'Starting torrent engine...' : 'Opening stream...';
      _error = null;
      _position = resumeAt ?? Duration.zero;
      if (resumeAt == null) _duration = Duration.zero;
      _scrubPreview = null;
      _playing = false;
      _buffering = true;
      _usedProxy = false;
      _usedTorrent = isTorrent;
      _torrentStatus = null;
      if (resetTrackChoices) {
        _hlsInfo = const WebOsHlsMasterInfo();
        _selectedVariant = null;
        _selectedAudio = null;
        _activeSubtitle = null;
        _subtitleTimeline = null;
      }
    });

    String urlToPlay = targetRawUrl;
    var mergedHeaders = <String, String>{
      ...playbackHeaders(stream),
      ...widget.headers,
    };

    try {
      if (isTorrent) {
        final resolvedTorrent = await _openTorrentUrl(
          targetRawUrl,
          generation: generation,
        );
        if (!mounted || _disposed || generation != _openGeneration) return;
        if (resolvedTorrent == null) {
          _handleCandidateFailure(
            index,
            generation: generation,
            message:
                'Torrent playback failed or TorrServer is unavailable on this TV.\n'
                'Open Sources to choose an HTTP/HLS or Debrid stream.',
            isUserSelection: isUserSelection,
          );
          return;
        }
        urlToPlay = resolvedTorrent;
        mergedHeaders = const {};
      } else {
        final uri = Uri.tryParse(targetRawUrl);
        if (uri == null ||
            !(uri.scheme == 'http' ||
                uri.scheme == 'https' ||
                uri.scheme == 'file')) {
          _handleCandidateFailure(
            index,
            generation: generation,
            message: 'Unsupported stream URL scheme: ${uri?.scheme ?? targetRawUrl}',
            isUserSelection: isUserSelection,
          );
          return;
        }
      }

      final resolvedUrl = await _bridge.resolvePlayableUrl(
        urlToPlay,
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
      if (resumeAt != null && resumeAt > Duration.zero) {
        try {
          await backend.seekTo(resumeAt);
        } catch (_) {}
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
        if (dur > Duration.zero) _duration = dur;
        _controlsVisible = true;
      });
      _startPositionPolling();
      _focusPlayPause();
      _scheduleHideControls();

      if (resetTrackChoices && !isTorrent && isWebOsHlsUrl(stream.url)) {
        unawaited(
          _loadHlsMasterMetadata(
            stream.url,
            mergedHeaders,
            generation: generation,
          ),
        );
      }
    } catch (e) {
      if (!mounted || _disposed || generation != _openGeneration) return;
      await _teardownBackend();
      _handleCandidateFailure(
        index,
        generation: generation,
        message: 'Playback error: $e',
        isUserSelection: isUserSelection,
      );
    }
  }

  Future<String?> _openTorrentUrl(
    String magnetOrTorrent, {
    required int generation,
  }) async {
    final service = TorrentService();
    // Safe cache tuned for LG UA82's 2 GB shared RAM with high read-ahead.
    service.bufferForNextStart(
      cacheMb: _torrentCacheMb,
      readAheadPercent: _torrentReadAheadPercent,
    );

    _torrentPollTimer?.cancel();
    _torrentPollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) async {
        if (!mounted || _disposed || generation != _openGeneration) return;
        final status = await service.getCurrentStatus();
        if (!mounted || _disposed || generation != _openGeneration) return;
        if (status != null) {
          setState(() {
            _torrentStatus = status;
            _loadingMessage =
                'Buffering torrent: ${status.seeds} seeds • ${status.peers} peers • ${status.speedString}';
          });
        }
      },
    );

    try {
      setState(() => _loadingMessage = 'Starting torrent engine & fetching metadata...');
      final url = await service.getStreamUrl(magnetOrTorrent);
      return url;
    } finally {
      _torrentPollTimer?.cancel();
      _torrentPollTimer = null;
    }
  }

  Future<void> _stopTorrentEngine() async {
    _torrentPollTimer?.cancel();
    _torrentPollTimer = null;
    try {
      await TorrentService().stop();
    } catch (_) {}
  }

  void _handleCandidateFailure(
    int failedIndex, {
    required int generation,
    required String message,
    required bool isUserSelection,
  }) {
    _failedIndices.add(failedIndex);
    final hasOtherHttp = _candidates.asMap().entries.any(
          (e) =>
              !_failedIndices.contains(e.key) &&
              !isTorrentStreamUrl(e.value.url),
        );

    if (!isUserSelection && _autoFailoverAttempts < _maxAutoFailovers) {
      final nextIndex = _findNextAutoCandidate(
        failedIndex,
        preferNonTorrent: hasOtherHttp,
      );
      if (nextIndex != null) {
        _autoFailoverAttempts++;
        unawaited(
          _openCandidate(
            nextIndex,
            generation: generation,
            isUserSelection: false,
          ),
        );
        return;
      }
    }

    _setError(message);
  }

  int? _findNextAutoCandidate(
    int fromIndex, {
    required bool preferNonTorrent,
  }) {
    for (var offset = 1; offset < _candidates.length; offset++) {
      final idx = (fromIndex + offset) % _candidates.length;
      if (_failedIndices.contains(idx)) continue;
      if (preferNonTorrent && isTorrentStreamUrl(_candidates[idx].url)) {
        continue;
      }
      return idx;
    }
    return null;
  }

  Future<void> _loadHlsMasterMetadata(
    String masterUrl,
    Map<String, String> headers, {
    required int generation,
  }) async {
    try {
      final dio = ref.read(dioClientProvider);
      final resp = await dio.get<String>(
        masterUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: headers.isEmpty ? null : headers,
          receiveTimeout: const Duration(seconds: 8),
        ),
      );
      if (!mounted || _disposed || generation != _openGeneration) return;
      final body = resp.data;
      if (body == null || body.isEmpty) return;
      final info = parseWebOsHlsMaster(body, masterUrl);
      if (!info.isEmpty && mounted) {
        setState(() => _hlsInfo = info);
      }
    } catch (_) {
      // Master metadata is optional — leave Quality/Audio sheets graceful.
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
      if (_scrubPreview == null) {
        _position = state.position;
      }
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
    _handleCandidateFailure(
      _streamIndex,
      generation: generation,
      message: 'Playback error: $message',
      isUserSelection: false,
    );
  }

  void _startPositionPolling() {
    _positionPollTimer?.cancel();
    _positionPollTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) async {
        final backend = _backend;
        if (!mounted || _disposed || backend == null) return;
        try {
          final pos = await backend.position;
          final dur = await backend.duration;
          if (!mounted || _disposed) return;
          if ((_scrubPreview == null && pos != _position) ||
              (dur > Duration.zero && dur != _duration)) {
            setState(() {
              if (_scrubPreview == null) _position = pos;
              if (dur > Duration.zero) _duration = dur;
            });
          }
        } catch (_) {}
      },
    );
  }

  Future<void> _loadSubtitleTrack(SubtitleFile? track) async {
    if (track == null) {
      setState(() {
        _activeSubtitle = null;
        _subtitleTimeline = null;
        _loadingSubtitle = false;
      });
      return;
    }

    setState(() {
      _activeSubtitle = track;
      _loadingSubtitle = true;
    });

    try {
      final dio = ref.read(dioClientProvider);
      final resp = await dio.get<List<int>>(
        track.url,
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(seconds: 12),
        ),
      );
      final bytes = resp.data;
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Empty subtitle file');
      }
      final text = utf8.decode(bytes, allowMalformed: true);
      final cues = parseSubtitles(text);
      if (cues == null || cues.isEmpty) {
        throw StateError('No cues parsed');
      }
      if (!mounted || _disposed || _activeSubtitle != track) return;
      setState(() {
        _subtitleTimeline = SubtitleTimeline(cues);
        _loadingSubtitle = false;
      });
    } catch (_) {
      if (!mounted || _disposed || _activeSubtitle != track) return;
      setState(() {
        _subtitleTimeline = null;
        _loadingSubtitle = false;
      });
    }
  }

  void _setError(String message) {
    if (!mounted || _disposed) return;
    setState(() {
      _loading = false;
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
      if (mounted &&
          !_sheetOpen &&
          _controlsVisible &&
          _playPauseFocusNode.canRequestFocus) {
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
        if (_sheetOpen) {
          Navigator.of(context).maybePop();
        } else {
          _exitPlayer();
        }
      case CompanionRemoteKey.playPause:
        _showControlsTemporarily();
        unawaited(_togglePlayPause());
      case CompanionRemoteKey.seekBack:
        _showControlsTemporarily();
        unawaited(_seekBy(const Duration(seconds: -10)));
      case CompanionRemoteKey.seekForward:
        _showControlsTemporarily();
        unawaited(_seekBy(const Duration(seconds: 10)));
      case CompanionRemoteKey.subtitles:
        unawaited(_showSubtitlesSheet());
      case CompanionRemoteKey.audioTrack:
        unawaited(_showAudioSheet());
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

  Future<void> _selectSourceIndex(int idx) async {
    if (idx < 0 || idx >= _candidates.length) return;
    final generation = ++_openGeneration;
    await _openCandidate(idx, generation: generation, isUserSelection: true);
  }

  Future<void> _selectNextSource() async {
    if (_candidates.length <= 1) return;
    final next = (_streamIndex + 1) % _candidates.length;
    await _selectSourceIndex(next);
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
    final current = _scrubPreview ?? await backend.position;
    var next = current + delta;
    if (next < Duration.zero) next = Duration.zero;
    if (_duration > Duration.zero && next > _duration) next = _duration;
    await backend.seekTo(next);
    if (mounted) {
      setState(() {
        _scrubPreview = null;
        _position = next;
      });
    }
  }

  Future<void> _seekTo(Duration target) async {
    final backend = _backend;
    if (backend == null) return;
    var next = target;
    if (next < Duration.zero) next = Duration.zero;
    if (_duration > Duration.zero && next > _duration) next = _duration;
    await backend.seekTo(next);
    if (mounted) {
      setState(() {
        _scrubPreview = null;
        _position = next;
      });
    }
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
    if (_sheetOpen) return;
    _hideControlsTimer = Timer(const Duration(seconds: 7), () {
      if (mounted && !_sheetOpen && _playing && _error == null) {
        setState(() {
          _controlsVisible = false;
          _scrubPreview = null;
        });
        if (_rootFocusNode.canRequestFocus) _rootFocusNode.requestFocus();
      }
    });
  }

  KeyEventResult _onSeekKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final mapped = WebOsRemoteKeys.fromLogicalKey(event.logicalKey);
    _scheduleHideControls();
    if (mapped == CompanionRemoteKey.left ||
        mapped == CompanionRemoteKey.right) {
      if (_duration <= Duration.zero) return KeyEventResult.handled;
      final step = mapped == CompanionRemoteKey.right
          ? const Duration(seconds: 15)
          : const Duration(seconds: -15);
      final base = _scrubPreview ?? _position;
      var next = base + step;
      if (next < Duration.zero) next = Duration.zero;
      if (next > _duration) next = _duration;
      setState(() => _scrubPreview = next);
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.ok) {
      if (_scrubPreview != null) {
        unawaited(_seekTo(_scrubPreview!));
      } else {
        unawaited(_togglePlayPause());
      }
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.down) {
      _playPauseFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    if (mapped == CompanionRemoteKey.up) {
      _topBackFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_sheetOpen) return KeyEventResult.ignored;

    final mapped = WebOsRemoteKeys.fromLogicalKey(event.logicalKey);
    if (mapped == CompanionRemoteKey.back) {
      _exitPlayer();
      return KeyEventResult.handled;
    }

    // Dedicated transport / color keys always act immediately.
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
        mapped == CompanionRemoteKey.info ||
        mapped == CompanionRemoteKey.subtitles ||
        mapped == CompanionRemoteKey.audioTrack) {
      _handleShortcut(mapped!);
      return KeyEventResult.handled;
    }

    if (_error != null) {
      return KeyEventResult.ignored;
    }

    if (_controlsVisible) {
      _scheduleHideControls();
      if (_seekFocusNode.hasFocus) {
        return KeyEventResult.ignored;
      }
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
        final primary = FocusManager.instance.primaryFocus;
        if (primary == null || !_hasControlFocus) {
          _focusPlayPause();
          return KeyEventResult.handled;
        }
        if (primary == _topBackFocusNode) {
          if (mapped == CompanionRemoteKey.down) {
            _seekFocusNode.requestFocus();
          }
          return KeyEventResult.handled;
        }
        final row = _bottomRowNodes;
        final idx = row.indexOf(primary);
        if (idx >= 0) {
          if (mapped == CompanionRemoteKey.right) {
            if (idx + 1 < row.length) row[idx + 1].requestFocus();
            return KeyEventResult.handled;
          }
          if (mapped == CompanionRemoteKey.left) {
            if (idx > 0) row[idx - 1].requestFocus();
            return KeyEventResult.handled;
          }
          if (mapped == CompanionRemoteKey.up) {
            _seekFocusNode.requestFocus();
            return KeyEventResult.handled;
          }
          if (mapped == CompanionRemoteKey.down) {
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      }
      return KeyEventResult.ignored;
    }

    // Controls hidden: direct remote shortcuts.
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

  // ---------------------------------------------------------------------------
  // TV D-pad Picker Sheets
  // ---------------------------------------------------------------------------

  Future<T?> _openSheet<T>(WidgetBuilder builder) async {
    _hideControlsTimer?.cancel();
    setState(() => _sheetOpen = true);
    try {
      return await showDialog<T>(
        context: context,
        barrierColor: Colors.black54,
        builder: builder,
      );
    } finally {
      if (mounted) {
        setState(() => _sheetOpen = false);
        _scheduleHideControls();
      }
    }
  }

  Future<void> _showSourcesSheet() async {
    if (_candidates.isEmpty) return;
    final picked = await _openSheet<int>(
      (ctx) => _SourcesDialog(
        candidates: _candidates,
        currentIndex: _streamIndex,
        failedIndices: _failedIndices,
      ),
    );
    if (picked != null && mounted) {
      unawaited(_selectSourceIndex(picked));
    }
  }

  Future<void> _showQualitySheet() async {
    final stream = _activeStream;
    final variants = _hlsInfo.variants;
    final choice = await _openSheet<String>(
      (ctx) => _PickerDialog(
        title: 'Quality',
        subtitle: variants.isEmpty
            ? 'Single quality stream (${stream?.source ?? "Unknown"})'
            : 'Choose HLS rendition',
        children: [
          _PickerTile(
            autofocus: _selectedVariant == null,
            selected: _selectedVariant == null,
            title: variants.isEmpty ? 'Auto / Default' : 'Auto (Adaptive)',
            subtitle: stream?.quality != null && stream!.quality! > 0
                ? '${stream.quality}p'
                : null,
            trailing: _selectedVariant == null
                ? const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20)
                : null,
            onTap: () => Navigator.of(ctx).pop('__auto__'),
          ),
          for (final v in variants)
            _PickerTile(
              autofocus: _selectedVariant?.url == v.url,
              selected: _selectedVariant?.url == v.url,
              title: v.label,
              subtitle: v.bandwidth != null
                  ? '${(v.bandwidth! / 1000000).toStringAsFixed(1)} Mbps'
                  : null,
              trailing: _selectedVariant?.url == v.url
                  ? const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20)
                  : null,
              onTap: () => Navigator.of(ctx).pop(v.url),
            ),
        ],
      ),
    );

    if (choice == null || !mounted || stream == null) return;
    if (choice == '__auto__') {
      if (_selectedVariant == null) return;
      _selectedVariant = null;
      final gen = ++_openGeneration;
      unawaited(
        _openCandidate(
          _streamIndex,
          generation: gen,
          overrideUrl: stream.url,
          resumeAt: _position,
          resetTrackChoices: false,
        ),
      );
      return;
    }

    final variant = variants.where((v) => v.url == choice).firstOrNull;
    if (variant == null || _selectedVariant?.url == variant.url) return;
    _selectedVariant = variant;
    final gen = ++_openGeneration;
    unawaited(
      _openCandidate(
        _streamIndex,
        generation: gen,
        overrideUrl: variant.url,
        resumeAt: _position,
        resetTrackChoices: false,
      ),
    );
  }

  Future<void> _showAudioSheet() async {
    final tracks = _hlsInfo.audioTracks;
    final activeText =
        '${_activeStream?.displaySource ?? ''} ${_activeStream?.details ?? ''}';
    final detectedAudio = extractSourceAudioTags(activeText);
    final choice = await _openSheet<WebOsHlsAudioTrack>(
      (ctx) => _PickerDialog(
        title: 'Audio',
        subtitle: tracks.isEmpty
            ? 'Embedded MP4/MKV audio tracks cannot be switched via webOS video_player. Use Sources to pick another dub/language stream.'
            : 'HLS alternate audio tracks',
        children: [
          if (tracks.isEmpty)
            _PickerTile(
              autofocus: true,
              selected: true,
              title: detectedAudio.isNotEmpty
                  ? 'Default (${detectedAudio.join(' / ')})'
                  : 'Default track',
              subtitle: _activeStream?.source,
              trailing: const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20),
              onTap: () => Navigator.of(ctx).pop(),
            )
          else
            for (final t in tracks)
              _PickerTile(
                autofocus: (_selectedAudio?.uri ?? '') == (t.uri ?? '') &&
                    _selectedAudio?.name == t.name,
                selected: _selectedAudio == t ||
                    (_selectedAudio == null && t.isDefault),
                title: t.name,
                subtitle: t.language,
                trailing: (_selectedAudio == t ||
                        (_selectedAudio == null && t.isDefault))
                    ? const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20)
                    : null,
                onTap: () => Navigator.of(ctx).pop(t),
              ),
        ],
      ),
    );

    if (choice == null || !mounted || choice.uri == null) return;
    _selectedAudio = choice;
    final gen = ++_openGeneration;
    unawaited(
      _openCandidate(
        _streamIndex,
        generation: gen,
        overrideUrl: choice.uri,
        resumeAt: _position,
        resetTrackChoices: false,
      ),
    );
  }

  Future<void> _showSubtitlesSheet() async {
    final subs = _activeStream?.subtitles ?? const <SubtitleFile>[];
    await _openSheet<void>(
      (ctx) => _PickerDialog(
        title: 'Subtitles',
        subtitle: subs.isEmpty
            ? 'No sidecar subtitles provided by this source'
            : '${subs.length} track(s) available',
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                const Text(
                  'Size:',
                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                ),
                const SizedBox(width: 10),
                for (final size in WebOsSubtitleSize.values) ...[
                  ChoiceChip(
                    label: Text(size.label),
                    selected: _subtitleSize == size,
                    onSelected: (_) {
                      setState(() => _subtitleSize = size);
                      Navigator.of(ctx).pop();
                    },
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          _PickerTile(
            autofocus: _activeSubtitle == null,
            selected: _activeSubtitle == null,
            title: 'Off',
            trailing: _activeSubtitle == null
                ? const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20)
                : null,
            onTap: () {
              unawaited(_loadSubtitleTrack(null));
              Navigator.of(ctx).pop();
            },
          ),
          for (final sub in subs)
            _PickerTile(
              autofocus: _activeSubtitle?.url == sub.url,
              selected: _activeSubtitle?.url == sub.url,
              title: sub.label,
              subtitle: sub.lang,
              trailing: _activeSubtitle?.url == sub.url
                  ? const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20)
                  : null,
              onTap: () {
                unawaited(_loadSubtitleTrack(sub));
                Navigator.of(ctx).pop();
              },
            ),
        ],
      ),
    );
  }

  Future<void> _showFitModeSheet() async {
    final picked = await _openSheet<WebOsVideoFitMode>(
      (ctx) => _PickerDialog(
        title: 'Screen Fit',
        subtitle: 'Current: ${_fitMode.label}',
        children: [
          for (final mode in WebOsVideoFitMode.values)
            _PickerTile(
              autofocus: _fitMode == mode,
              selected: _fitMode == mode,
              title: mode.label,
              trailing: _fitMode == mode
                  ? const Icon(Icons.check_circle_rounded, color: Color(0xFF60A5FA), size: 20)
                  : null,
              onTap: () => Navigator.of(ctx).pop(mode),
            ),
        ],
      ),
    );
    if (picked != null && mounted) {
      setState(() => _fitMode = picked);
    }
  }

  Future<void> _teardownBackend() async {
    _positionPollTimer?.cancel();
    _positionPollTimer = null;
    _torrentPollTimer?.cancel();
    _torrentPollTimer = null;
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
    _torrentPollTimer?.cancel();
    unawaited(_companionSub?.cancel());
    unawaited(_teardownBackend());
    if (_usedTorrent) {
      unawaited(_stopTorrentEngine());
    }
    _rootFocusNode.dispose();
    _topBackFocusNode.dispose();
    _seekFocusNode.dispose();
    _replayFocusNode.dispose();
    _playPauseFocusNode.dispose();
    _forwardFocusNode.dispose();
    _sourcesFocusNode.dispose();
    _qualityFocusNode.dispose();
    _audioFocusNode.dispose();
    _subtitlesFocusNode.dispose();
    _fitFocusNode.dispose();
    _exitFocusNode.dispose();
    _errorBackFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.episode?.name.isNotEmpty == true
        ? '${widget.item.title} — ${widget.episode!.name}'
        : widget.item.title;
    final activePos = _scrubPreview ?? _position;
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1;
    final sliderMs = activePos.inMilliseconds.clamp(0, maxMs).toDouble();
    final activeStream = _activeStream;
    final activeCues = _subtitleTimeline?.at(_position) ?? const <SubtitleCue>[];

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
                    _backend!.buildVideoSurface(fitMode: _fitMode)
                  else if (_loading || _error != null)
                    const ColoredBox(color: Color(0xFF0B0D12)),

                  // Live sidecar subtitles overlay.
                  if (activeCues.isNotEmpty && _error == null)
                    Positioned(
                      left: 48,
                      right: 48,
                      bottom: _controlsVisible ? 156 : 42,
                      child: IgnorePointer(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final cue in activeCues)
                              Container(
                                margin: const EdgeInsets.only(top: 4),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0x99000000),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  cue.text,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: _subtitleSize.fontSize,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                    shadows: const [
                                      Shadow(
                                        color: Colors.black,
                                        blurRadius: 4,
                                        offset: Offset(0, 1),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),

                  if (_loading || _buffering)
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          if (_loading) ...[
                            const SizedBox(height: 14),
                            Text(
                              _loadingMessage,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 14,
                              ),
                            ),
                            if (_torrentStatus != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                _torrentStatus!.status,
                                style: const TextStyle(
                                  color: Color(0xFF60A5FA),
                                  fontSize: 12,
                                ),
                              ),
                            ],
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
                        icon: const Icon(
                          Icons.arrow_back_rounded,
                          color: Colors.white,
                        ),
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0x99000000),
                        ),
                      ),
                    ),

                  if (_error != null)
                    Center(
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 680),
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: const Color(0xEE151922),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.tv_off_rounded,
                              color: Colors.amber,
                              size: 42,
                            ),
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
                            const SizedBox(height: 20),
                            Wrap(
                              spacing: 12,
                              runSpacing: 10,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton(
                                  focusNode: _errorBackFocusNode,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: Colors.white,
                                    foregroundColor: Colors.black,
                                  ),
                                  onPressed: _exitPlayer,
                                  child: const Text('Back'),
                                ),
                                OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: const BorderSide(color: Colors.white54),
                                  ),
                                  onPressed: () {
                                    final gen = ++_openGeneration;
                                    unawaited(
                                      _openCandidate(
                                        _streamIndex,
                                        generation: gen,
                                        isUserSelection: true,
                                      ),
                                    );
                                  },
                                  child: const Text('Retry'),
                                ),
                                if (_candidates.isNotEmpty)
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: const BorderSide(
                                        color: Color(0xFF60A5FA),
                                      ),
                                    ),
                                    onPressed: () => unawaited(_showSourcesSheet()),
                                    icon: const Icon(Icons.list_rounded, size: 18),
                                    label: Text(
                                      'Sources (${_streamIndex + 1}/${_candidates.length})',
                                    ),
                                  ),
                                if (_candidates.length > 1)
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: const BorderSide(color: Colors.white54),
                                    ),
                                    onPressed: () => unawaited(_selectNextSource()),
                                    child: const Text('Next'),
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
                        padding: const EdgeInsets.fromLTRB(32, 24, 32, 18),
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Color(0xE6000000)],
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              [
                                '${_formatDuration(activePos)} / ${_formatDuration(_duration)}',
                                if (_scrubPreview != null) 'Seek preview',
                                if (activeStream != null) activeStream.source,
                                if (_selectedVariant != null)
                                  _selectedVariant!.label,
                                if (_candidates.length > 1)
                                  'Source ${_streamIndex + 1}/${_candidates.length}',
                                if (_usedTorrent) 'Torrent',
                                if (_usedProxy) 'Proxy',
                                if (_loadingSubtitle) 'Loading subs…',
                              ].join('  •  '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFCBD5E1),
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            // Focusable D-pad + pointer scrub bar.
                            Focus(
                              focusNode: _seekFocusNode,
                              onKeyEvent: _onSeekKeyEvent,
                              child: Builder(
                                builder: (context) {
                                  final focused = Focus.of(context).hasFocus;
                                  return SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: focused ? 6 : 4,
                                      activeTrackColor: focused
                                          ? const Color(0xFF60A5FA)
                                          : const Color(0xFF3B82F6),
                                      inactiveTrackColor: Colors.white24,
                                      thumbColor: Colors.white,
                                      thumbShape: RoundSliderThumbShape(
                                        enabledThumbRadius: focused ? 9 : 6,
                                      ),
                                      overlayColor: const Color(0x4460A5FA),
                                    ),
                                    child: Slider(
                                      min: 0,
                                      max: maxMs.toDouble(),
                                      value: sliderMs,
                                      onChanged: _duration > Duration.zero
                                          ? (v) {
                                              _scheduleHideControls();
                                              setState(() {
                                                _scrubPreview = Duration(
                                                  milliseconds: v.round(),
                                                );
                                              });
                                            }
                                          : null,
                                      onChangeEnd: _duration > Duration.zero
                                          ? (v) => unawaited(
                                                _seekTo(
                                                  Duration(
                                                    milliseconds: v.round(),
                                                  ),
                                                ),
                                              )
                                          : null,
                                    ),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(height: 2),
                            LayoutBuilder(
                              builder: (context, constraints) =>
                                  SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minWidth: constraints.maxWidth,
                                  ),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          _ControlIconButton(
                                            focusNode: _replayFocusNode,
                                            tooltip: 'Back 10s',
                                            icon: Icons.replay_10_rounded,
                                            size: 26,
                                            onPressed: () => _handleShortcut(
                                              CompanionRemoteKey.seekBack,
                                            ),
                                          ),
                                          _ControlIconButton(
                                            focusNode: _playPauseFocusNode,
                                            tooltip: _playing ? 'Pause' : 'Play',
                                            icon: _playing
                                                ? Icons.pause_circle_filled_rounded
                                                : Icons.play_circle_filled_rounded,
                                            size: 38,
                                            onPressed: () => _handleShortcut(
                                              CompanionRemoteKey.playPause,
                                            ),
                                          ),
                                          _ControlIconButton(
                                            focusNode: _forwardFocusNode,
                                            tooltip: 'Forward 10s',
                                            icon: Icons.forward_10_rounded,
                                            size: 26,
                                            onPressed: () => _handleShortcut(
                                              CompanionRemoteKey.seekForward,
                                            ),
                                          ),
                                          if (_candidates.isNotEmpty) ...[
                                            const SizedBox(width: 4),
                                            _ControlTextButton(
                                              focusNode: _sourcesFocusNode,
                                              icon: Icons.list_rounded,
                                              label: _candidates.length > 1
                                                  ? 'Sources ${_streamIndex + 1}/${_candidates.length}'
                                                  : 'Sources',
                                              onPressed: () => unawaited(
                                                _showSourcesSheet(),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          _ControlIconButton(
                                            focusNode: _qualityFocusNode,
                                            tooltip: 'Quality',
                                            icon: Icons.high_quality_rounded,
                                            size: 24,
                                            onPressed: () => unawaited(
                                              _showQualitySheet(),
                                            ),
                                          ),
                                          _ControlIconButton(
                                            focusNode: _audioFocusNode,
                                            tooltip: 'Audio',
                                            icon: Icons.audiotrack_rounded,
                                            size: 24,
                                            onPressed: () =>
                                                unawaited(_showAudioSheet()),
                                          ),
                                          _ControlIconButton(
                                            focusNode: _subtitlesFocusNode,
                                            tooltip: 'Subtitles',
                                            icon: _activeSubtitle != null
                                                ? Icons.subtitles_rounded
                                                : Icons.subtitles_outlined,
                                            size: 24,
                                            onPressed: () => unawaited(
                                              _showSubtitlesSheet(),
                                            ),
                                          ),
                                          _ControlTextButton(
                                            focusNode: _fitFocusNode,
                                            icon: Icons.aspect_ratio_rounded,
                                            label: _fitMode.label,
                                            onPressed: () =>
                                                unawaited(_showFitModeSheet()),
                                          ),
                                          _ControlTextButton(
                                            focusNode: _exitFocusNode,
                                            icon: Icons.arrow_back_rounded,
                                            label: 'Exit',
                                            onPressed: _exitPlayer,
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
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

class _ControlIconButton extends StatelessWidget {
  const _ControlIconButton({
    required this.focusNode,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.size = 24,
  });

  final FocusNode focusNode;
  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;
  final double size;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      focusNode: focusNode,
      tooltip: tooltip,
      onPressed: onPressed,
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? const Color(0x5560A5FA)
              : Colors.transparent,
        ),
        side: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? const BorderSide(color: Color(0xFF60A5FA), width: 1.5)
              : BorderSide.none,
        ),
      ),
      icon: Icon(icon, color: Colors.white, size: size),
    );
  }
}

class _ControlTextButton extends StatelessWidget {
  const _ControlTextButton({
    required this.focusNode,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final FocusNode focusNode;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      focusNode: focusNode,
      onPressed: onPressed,
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(Colors.white),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? const Color(0x5560A5FA)
              : Colors.transparent,
        ),
        side: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? const BorderSide(color: Color(0xFF60A5FA), width: 1.5)
              : BorderSide.none,
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
      ),
      icon: Icon(icon, color: Colors.white, size: 18),
      label: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 13),
      ),
    );
  }
}

class _PickerDialog extends StatelessWidget {
  const _PickerDialog({
    required this.title,
    required this.children,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xF0151922),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Colors.white12),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 520),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white70),
                  ),
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: const TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 13,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: children,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickerTile extends StatelessWidget {
  const _PickerTile({
    required this.title,
    required this.onTap,
    this.subtitle,
    this.trailing,
    this.selected = false,
    this.autofocus = false,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool selected;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        autofocus: autofocus,
        borderRadius: BorderRadius.circular(12),
        focusColor: const Color(0x4460A5FA),
        hoverColor: const Color(0x2260A5FA),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? const Color(0x333B82F6)
                : const Color(0xFF1C2230),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? const Color(0xFF60A5FA) : Colors.white10,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF94A3B8),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 10),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum _SourceFilter {
  all('All'),
  hd('1080p/4K'),
  multiAudio('Multi/Dual'),
  direct('HTTP/HLS'),
  torrent('Torrent');

  const _SourceFilter(this.label);
  final String label;
}

class _SourcesDialog extends StatefulWidget {
  const _SourcesDialog({
    required this.candidates,
    required this.currentIndex,
    required this.failedIndices,
  });

  final List<StreamResult> candidates;
  final int currentIndex;
  final Set<int> failedIndices;

  @override
  State<_SourcesDialog> createState() => _SourcesDialogState();
}

class _SourcesDialogState extends State<_SourcesDialog> {
  _SourceFilter _filter = _SourceFilter.all;

  List<int> get _filteredIndices {
    final out = <int>[];
    for (var i = 0; i < widget.candidates.length; i++) {
      final s = widget.candidates[i];
      final combined = '${s.displaySource} ${s.details ?? ''}';
      final isTorrent = isTorrentStreamUrl(s.url);
      final q = s.quality ?? 0;
      final audioTags = extractSourceAudioTags(combined);
      final matches = switch (_filter) {
        _SourceFilter.all => true,
        _SourceFilter.hd =>
          q >= 1080 ||
              RegExp(r'\b(2160p|4k|uhd|1080p)\b', caseSensitive: false)
                  .hasMatch(combined),
        _SourceFilter.multiAudio => audioTags.contains('Multi Audio') ||
            audioTags.contains('Dual Audio') ||
            audioTags.length >= 2,
        _SourceFilter.direct => !isTorrent,
        _SourceFilter.torrent => isTorrent,
      };
      if (matches) out.add(i);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final indices = _filteredIndices;
    return Dialog(
      backgroundColor: const Color(0xF2151922),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Colors.white12),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780, maxHeight: 500),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Sources (${indices.length}/${widget.candidates.length})',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          widget.failedIndices.isNotEmpty
                              ? '${widget.failedIndices.length} failed so far  •  Showing audio languages, codecs & release info'
                              : 'Showing audio languages, codecs & release info',
                          style: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white70),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final f in _SourceFilter.values) ...[
                      ChoiceChip(
                        label: Text(
                          f.label,
                          style: TextStyle(
                            color: _filter == f ? Colors.black : Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        selected: _filter == f,
                        selectedColor: const Color(0xFF60A5FA),
                        backgroundColor: const Color(0xFF1E2534),
                        side: BorderSide(
                          color: _filter == f
                              ? const Color(0xFF60A5FA)
                              : Colors.white12,
                        ),
                        onSelected: (_) => setState(() => _filter = f),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: indices.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'No sources match this filter.',
                            style: TextStyle(color: Colors.white60, fontSize: 14),
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: indices.length,
                        itemBuilder: (ctx, pos) {
                          final index = indices[pos];
                          final s = widget.candidates[index];
                          final isCurrent = index == widget.currentIndex;
                          final isFailed = widget.failedIndices.contains(index);
                          final isTorrent = isTorrentStreamUrl(s.url);
                          final isHls = isWebOsHlsUrl(s.url);
                          final hasHeaders = s.headers?.isNotEmpty ?? false;
                          final combined =
                              '${s.displaySource} ${s.details ?? ''}';
                          final audioTags = extractSourceAudioTags(combined);
                          final techTags = extractSourceTechTags(combined);

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 7),
                            child: InkWell(
                              autofocus: isCurrent || (pos == 0 && _filter != _SourceFilter.all),
                              borderRadius: BorderRadius.circular(12),
                              focusColor: const Color(0x4460A5FA),
                              hoverColor: const Color(0x2260A5FA),
                              onTap: () => Navigator.of(ctx).pop(index),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: isCurrent
                                      ? const Color(0x333B82F6)
                                      : const Color(0xFF1C2230),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: isCurrent
                                        ? const Color(0xFF60A5FA)
                                        : (isFailed
                                            ? const Color(0x66F87171)
                                            : Colors.white10),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(
                                      width: 28,
                                      child: Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          '${index + 1}',
                                          style: TextStyle(
                                            color: isCurrent
                                                ? const Color(0xFF60A5FA)
                                                : Colors.white54,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            s.displaySource,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          if (s.details != null &&
                                              s.details!.trim().isNotEmpty) ...[
                                            const SizedBox(height: 3),
                                            Text(
                                              s.details!,
                                              maxLines: 3,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Color(0xFFCBD5E1),
                                                fontSize: 11.5,
                                                height: 1.3,
                                              ),
                                            ),
                                          ],
                                          const SizedBox(height: 6),
                                          Wrap(
                                            spacing: 5,
                                            runSpacing: 4,
                                            children: [
                                              if (s.quality != null &&
                                                  s.quality! > 0)
                                                _MetaChip(
                                                  label: s.quality! >= 2160
                                                      ? '4K'
                                                      : (s.quality! >= 1440
                                                          ? '2K'
                                                          : '${s.quality}p'),
                                                  color: const Color(0xFF3B82F6),
                                                ),
                                              for (final tag in audioTags)
                                                _MetaChip(
                                                  label: tag,
                                                  color: const Color(0xFF10B981),
                                                ),
                                              for (final tag in techTags)
                                                _MetaChip(
                                                  label: tag,
                                                  color: const Color(0xFF6366F1),
                                                ),
                                              if (isTorrent)
                                                const _MetaChip(
                                                  label: 'Torrent',
                                                  color: Color(0xFFF59E0B),
                                                ),
                                              if (isHls)
                                                const _MetaChip(
                                                  label: 'HLS',
                                                  color: Color(0xFF0EA5E9),
                                                ),
                                              if (hasHeaders)
                                                const _MetaChip(
                                                  label: 'Proxy',
                                                  color: Color(0xFF64748B),
                                                ),
                                              if (isFailed)
                                                const _MetaChip(
                                                  label: 'Failed',
                                                  color: Color(0xFFEF4444),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (isCurrent) ...[
                                      const SizedBox(width: 8),
                                      const Icon(
                                        Icons.check_circle_rounded,
                                        color: Color(0xFF60A5FA),
                                        size: 20,
                                      ),
                                    ] else if (isFailed) ...[
                                      const SizedBox(width: 8),
                                      const Icon(
                                        Icons.error_outline_rounded,
                                        color: Color(0xFFF87171),
                                        size: 20,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.6), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.95),
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
