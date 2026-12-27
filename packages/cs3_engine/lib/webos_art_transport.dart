/// Bridges SkyStream's `Cs3Engine` JSON-RPC protocol to `sostk/cloudstream-webos-native`'s
/// on-device `art_standalone` (`dalvikvm`) JSON-lines service protocol.
///
/// Mirrors `apps/csweb-tv/src/runtime/runtime_launcher.cpp` so AArch64 ART boots
/// reliably on LG webOS TVs (including `low4g.so` preload, AOT stable symlink,
/// `trust/cacerts`, `ICU_DATA`, and `-Xbootclasspath`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Computes SHA-256 hex digest of [path].
typedef Sha256Provider = Future<String> Function(String path);

class WebOsArtConfig {
  const WebOsArtConfig({
    required this.runtimeDir,
    required this.dataDir,
    this.tmpDir = '/tmp/org.skystream.webos/art',
    this.arch = 'aarch64',
    this.maxHeapMb = 192,
    this.idleShutdown = const Duration(minutes: 5),
  });

  /// Root directory containing `lib/ld-musl-<arch>.so.1`, `usr/bin/dalvikvm`, and `csweb/`.
  final String runtimeDir;

  /// Writable directory for plugin SharedPreferences and extracted data.
  final String dataDir;

  /// Writable temp directory for ART scratch space (`art/`, `home/`, `runtime.log`).
  final String tmpDir;

  /// Target runtime architecture (`aarch64` for LG UA82 / 64-bit webOS, `armv7` for legacy).
  final String arch;

  /// Heap cap tuned for 2 GB RAM TVs like LG UA82 (webOS 26).
  final int maxHeapMb;

  /// Stops the ART child process after inactivity so TV RAM is reclaimed.
  final Duration idleShutdown;

  String get loaderName => arch == 'armv7' ? 'ld-musl-armhf.so.1' : 'ld-musl-$arch.so.1';
}

/// Request/response translator for `sostk`'s ART JSON-lines daemon.
///
/// Can be driven over a real `Process` ([start]) or injected streams ([fromStreams]) for unit testing.
class WebOsArtTransport {
  WebOsArtTransport._({
    required Stream<List<int>> stdout,
    required this._writeLine,
    required this._closeProcess,
    required Sha256Provider sha256Provider,
    Duration? idleShutdown,
  })  : _sha256 = sha256Provider,
        _idleShutdown = idleShutdown {
    _stdoutSub = stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onStreamClosed);
    _resetIdleTimer();
  }

  final void Function(String line) _writeLine;
  final Future<void> Function() _closeProcess;
  final Sha256Provider _sha256;
  final Duration? _idleShutdown;
  late final StreamSubscription<String> _stdoutSub;

  final _events = StreamController<String>.broadcast();
  final _pending = <String, _ArtRequestBucket>{};
  final _providerSections = <String, List<String>>{};
  final _ready = Completer<void>();
  Timer? _idleTimer;
  bool _closing = false;
  bool _closed = false;
  int _seq = 0;

  bool get isRunning => !_closing && !_closed;
  Future<void> get ready => _ready.future;
  Stream<String> get events => _events.stream;

  void _resetIdleTimer() {
    final timeout = _idleShutdown;
    _idleTimer?.cancel();
    if (timeout == null || timeout <= Duration.zero || _closing || _closed) {
      return;
    }
    _idleTimer = Timer(timeout, () {
      if (_pending.isEmpty && isRunning) {
        unawaited(close());
      } else {
        _resetIdleTimer();
      }
    });
  }

  /// Prepares the AOT boot image symlink matching `AOT.json`'s `stable_path`,
  /// falling back to imageless startup if unavailable.
  static Future<({String baseDir, List<String> aotArgs})> _prepareAot(String runtimeDir) async {
    final absoluteRuntimeDir = Directory(runtimeDir).absolute.path;
    final aotFile = File('$absoluteRuntimeDir/AOT.json');
    if (!await aotFile.exists()) {
      return (baseDir: absoluteRuntimeDir, aotArgs: const <String>[]);
    }
    try {
      final aot = jsonDecode(await aotFile.readAsString());
      if (aot is! Map<String, dynamic>) {
        return (baseDir: absoluteRuntimeDir, aotArgs: const <String>[]);
      }
      final stablePath = aot['stable_path'] as String?;
      final bcpEntries = (aot['bootclasspath'] as List?)?.whereType<String>().toList() ?? const [];
      if (stablePath == null || stablePath.isEmpty || bcpEntries.isEmpty) {
        return (baseDir: absoluteRuntimeDir, aotArgs: const <String>[]);
      }
      if (bcpEntries.any((entry) => entry.contains('..'))) {
        return (baseDir: absoluteRuntimeDir, aotArgs: const <String>[]);
      }

      final parent = File(stablePath).parent;
      await parent.create(recursive: true);
      final link = Link(stablePath);
      final entityType = await FileSystemEntity.type(stablePath, followLinks: false);
      if (entityType == FileSystemEntityType.link) {
        await link.delete();
      } else if (entityType != FileSystemEntityType.notFound) {
        return (baseDir: absoluteRuntimeDir, aotArgs: const <String>[]);
      }
      await link.create(absoluteRuntimeDir);

      final image = (aot['image'] as String?) ?? 'boot/boot.art';
      final bcp = bcpEntries.map((entry) => '$stablePath/$entry').join(':');
      return (
        baseDir: stablePath,
        aotArgs: <String>['-Ximage:$stablePath/$image', '-Xbootclasspath:$bcp'],
      );
    } catch (_) {
      return (baseDir: absoluteRuntimeDir, aotArgs: const <String>[]);
    }
  }

  static Future<String?> _readIcuVersion(String runtimeDir) async {
    final f = File('$runtimeDir/ICU_VERSION');
    if (!await f.exists()) return null;
    final lines = await f.readAsLines();
    final first = lines.isEmpty ? '' : lines.first.trim();
    return first.isEmpty ? null : first;
  }

  /// Launches the bundled `art_standalone` runtime via its musl loader using
  /// `sostk/cloudstream-webos-native`'s full webOS TV launch contract.
  static Future<WebOsArtTransport> start(
    WebOsArtConfig config, {
    required Sha256Provider sha256Provider,
    Duration readyTimeout = const Duration(seconds: 30),
  }) async {
    final rtDir = config.runtimeDir;
    final loaderFile = File('$rtDir/lib/${config.loaderName}');
    if (!await loaderFile.exists()) {
      throw FileSystemException(
        'CloudStream webOS ART runtime not found. Expected ${loaderFile.path}',
        loaderFile.path,
      );
    }

    await Directory(config.dataDir).create(recursive: true);
    await Directory('${config.tmpDir}/art').create(recursive: true);
    await Directory('${config.tmpDir}/home').create(recursive: true);

    final aot = await _prepareAot(rtDir);
    final rt = aot.baseDir;
    final icu = await _readIcuVersion(rtDir);
    final libs = '$rt/usr/lib:$rt/usr/lib/art:$rt/usr/lib/java/dex/art/natives:$rt/lib';

    final args = <String>['--library-path', libs];
    final low4g = File('$rtDir/lib/low4g.so');
    if (await low4g.exists()) {
      args
        ..add('--preload')
        ..add('$rt/lib/low4g.so');
    }

    args.addAll([
      '$rt/usr/bin/dalvikvm',
      '-Xmx${config.maxHeapMb}m',
      '-Xnoimage-dex2oat',
      '-Xcompiler-option',
      '--compiler-filter=verify',
      if (config.arch == 'armv7') '-Xint',
      ...aot.aotArgs,
      '-Djavax.net.ssl.trustStore=$rt/trust/cacerts',
      '-Djava.library.path=$rt/usr/lib/java/dex/art/natives',
      '-cp',
      '$rt/csweb/csweb-host.dex:$rt/csweb/cloudstream.jar',
      'org.csweb.loader.Main',
      '--data',
      config.dataDir,
      '--serve',
      '1',
    ]);

    final env = <String, String>{
      ...Platform.environment,
      'PATH': '$rt/bin:${Platform.environment['PATH'] ?? ''}',
      'ANDROID_DATA': '${config.tmpDir}/art',
      'HOME': '${config.tmpDir}/home',
    };
    if (icu != null && await Directory('$rtDir/usr/share/icu/$icu').exists()) {
      env['ICU_DATA'] = '$rt/usr/share/icu/$icu';
    }
    if (config.arch == 'armv7') {
      for (final opt in aot.aotArgs) {
        if (opt.startsWith('-Xbootclasspath:')) {
          env['BOOTCLASSPATH'] = opt.substring('-Xbootclasspath:'.length);
          break;
        }
      }
    }

    final process = await Process.start(
      '$rt/lib/${config.loaderName}',
      args,
      environment: env,
    );

    final stderrLog = File('${config.tmpDir}/runtime.log').openWrite(mode: FileMode.append);
    process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stderrLog.write, onDone: () => unawaited(stderrLog.close()));

    final transport = WebOsArtTransport._(
      stdout: process.stdout,
      writeLine: process.stdin.writeln,
      closeProcess: () async {
        try {
          process.stdin.writeln(jsonEncode({'id': 'shutdown', 'op': 'shutdown'}));
          await process.stdin.close();
        } catch (_) {}
        try {
          await process.exitCode.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          process.kill();
          await process.exitCode.timeout(
            const Duration(seconds: 2),
            onTimeout: () {
              process.kill(ProcessSignal.sigkill);
              return -1;
            },
          );
        }
      },
      sha256Provider: sha256Provider,
      idleShutdown: config.idleShutdown,
    );

    await transport.ready.timeout(readyTimeout);
    return transport;
  }

  /// Stream-injected constructor for deterministic host unit tests.
  static WebOsArtTransport fromStreams({
    required Stream<List<int>> stdout,
    required void Function(String line) writeLine,
    Future<void> Function()? closeProcess,
    Sha256Provider? sha256Provider,
    Duration? idleShutdown,
  }) =>
      WebOsArtTransport._(
        stdout: stdout,
        writeLine: writeLine,
        closeProcess: closeProcess ?? () async {},
        sha256Provider: sha256Provider ?? (_) async => '0' * 64,
        idleShutdown: idleShutdown,
      );

  /// Sends a SkyStream `Cs3Engine` JSON request and returns a `Cs3Engine` JSON response.
  Future<String> send(int id, String rawRequest) async {
    if (!isRunning) throw StateError('webOS ART runtime is stopped');
    _resetIdleTimer();
    final req = jsonDecode(rawRequest) as Map<String, dynamic>;
    final method = req['method'] as String;
    final params = (req['params'] as Map<String, dynamic>?) ?? const {};

    try {
      final result = await _dispatch(method, params);
      _resetIdleTimer();
      return jsonEncode({'id': id, 'result': result});
    } on _ArtError catch (e) {
      _resetIdleTimer();
      return jsonEncode({
        'id': id,
        'error': {'type': e.type, 'message': e.message},
      });
    }
  }

  Future<Object?> _dispatch(String method, Map<String, dynamic> params) async {
    switch (method) {
      case 'hello':
        await ready;
        return {'engine': 'webos-art', 'protocol': 1, 'runtime': 'art_standalone'};

      case 'loadPlugin':
        final path = params['path'] as String;
        final sha = (params['sha256'] as String?) ?? await _sha256(path);
        final events = await _callArt('load', {'plugin': path, 'sha256': sha});
        return _loadResult(events, pluginPath: path);

      case 'unloadPlugin':
        final path = params['path'] as String?;
        await _callArt('unload', {'plugin': path});
        if (path != null) _forgetPluginSections(path);
        return {'ok': true};

      case 'providers':
        final events = await _callArt('providers', const {});
        return _collect(events, 'provider').map(_normalizeProvider).toList(growable: false);

      case 'mainPage':
        final provider = params['provider']?.toString();
        final plugin = params['plugin']?.toString();
        final rawSection = params['section'];
        final sectionIndex = await _resolveSectionIndex(
          provider: provider,
          plugin: plugin,
          rawSection: rawSection,
        );
        final events = await _callArt(
          'mainpage',
          {
            'provider': provider,
            if (params['page'] != null) 'page': params['page'],
            'section': ?sectionIndex,
            'plugin': ?plugin,
          },
          allowEmpty: true,
        );
        return {
          'sections': _groupSections(
            events,
            fallbackName: (rawSection is String && rawSection.trim().isNotEmpty)
                ? rawSection.trim()
                : (provider ?? ''),
          ),
        };

      case 'search':
        final events = await _callArt(
          'search',
          {
            if (params['provider'] != null) 'provider': params['provider'],
            if (params['plugin'] != null) 'plugin': params['plugin'],
            'query': params['query'] ?? '',
          },
          allowEmpty: true,
        );
        return {'items': _collect(events, 'result')};

      case 'load':
        final events = await _callArt(
          'details',
          {
            if (params['provider'] != null) 'provider': params['provider'],
            if (params['plugin'] != null) 'plugin': params['plugin'],
            'url': params['url'],
            'limit': 200,
          },
          allowEmpty: true,
        );
        final rawDetails = _lastOf(events, 'details');
        if (rawDetails == null) {
          throw _ArtError('NotFound', 'Provider returned no details for ${params['url']}');
        }
        return _normalizeDetails(rawDetails, _collect(events, 'episode'));

      case 'loadLinks':
        final events = await _callArt(
          'links',
          {
            if (params['provider'] != null) 'provider': params['provider'],
            if (params['plugin'] != null) 'plugin': params['plugin'],
            'url': params['data'],
            'withHeaders': true,
          },
          allowEmpty: true,
        );
        return {
          'links': _collect(events, 'link').map(_normalizeLink).toList(growable: false),
          'subtitles': _collect(events, 'subtitle'),
        };

      case 'setRepositories':
      case 'setLanguage':
      case 'setClearances':
        return {'ok': true, 'noop': true};

      case 'openSettings':
        final reqId = _nextId();
        _writeLine(jsonEncode({'id': reqId, 'op': 'settings', 'plugin': params['path']}));
        return {'session': int.tryParse(reqId.replaceFirst('r', '')) ?? 1};

      case 'uiAction':
        _writeLine(jsonEncode({
          'op': 'answer',
          'dialog': params['node'],
          'action': params['action'],
          if (params.containsKey('value')) 'value': params['value'],
        }));
        return {'ok': true};

      case 'closeUi':
        final target = 'r${params['session']}';
        _writeLine(jsonEncode({'id': _nextId(), 'op': 'cancel', 'target': target}));
        return {'ok': true};

      case 'reloadPlugin':
        final path = params['path'] as String;
        await _callArt('unload', {'plugin': path});
        _forgetPluginSections(path);
        final sha = (params['sha256'] as String?) ?? await _sha256(path);
        final events = await _callArt('load', {'plugin': path, 'sha256': sha});
        return _loadResult(events, pluginPath: path);

      default:
        throw _ArtError('UnsupportedMethod', 'Method "$method" is not supported on webOS ART runtime');
    }
  }

  String _nextId() => 'r${++_seq}';

  Future<List<Map<String, dynamic>>> _callArt(
    String op,
    Map<String, Object?> fields, {
    bool allowEmpty = false,
  }) {
    final id = _nextId();
    final bucket = _ArtRequestBucket(allowEmpty: allowEmpty);
    _pending[id] = bucket;
    _writeLine(jsonEncode({'id': id, 'op': op, ...fields}));
    return bucket.completer.future;
  }

  void _onLine(String line) {
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;

    final event = decoded['event'] as String?;
    if (event == 'ready') {
      if (!_ready.isCompleted) _ready.complete();
      return;
    }

    final reqId = decoded['id'] as String?;
    final bucket = reqId == null ? null : _pending[reqId];
    if (bucket != null) {
      if (event == 'error') {
        bucket.lastError = (decoded['message'] as String?) ?? (decoded['error'] as String?) ?? 'ART error';
        return;
      }
      if (event == 'done') {
        _pending.remove(reqId);
        if (decoded['ok'] == true || (bucket.allowEmpty && bucket.lastError == null)) {
          bucket.completer.complete(bucket.events);
        } else {
          bucket.completer.completeError(
            _ArtError('ArtRuntimeError', bucket.lastError ?? 'Request failed ($reqId)'),
          );
        }
        return;
      }
      bucket.events.add(decoded);
      if (event == 'dialog' || event == 'dialog_closed') {
        if (!_events.isClosed) _events.add(line);
      }
      return;
    }

    if (event != null && !_events.isClosed) {
      _events.add(line);
    }
  }

  void _onStreamClosed() {
    _closed = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    final err = _ArtError('RuntimeExited', 'webOS ART process terminated');
    for (final bucket in _pending.values) {
      if (!bucket.completer.isCompleted) bucket.completer.completeError(err);
    }
    _pending.clear();
    if (!_ready.isCompleted) _ready.completeError(err);
  }

  Map<String, dynamic> _loadResult(List<Map<String, dynamic>> events, {String? pluginPath}) {
    final providers = _collect(events, 'provider')
        .map((raw) => _normalizeProvider(raw, fallbackPluginPath: pluginPath))
        .toList(growable: false);
    final loaded = _lastOf(events, 'loaded');
    final settings = _collect(events, 'settings');
    final hasSettings = loaded?['settings'] is bool ? loaded!['settings'] as bool : settings.isNotEmpty;
    return {
      'providers': providers,
      'loaded': loaded,
      'settings': settings,
      'hasSettings': hasSettings,
    };
  }

  static String _sectionKey(String? plugin, String provider) =>
      plugin == null || plugin.isEmpty ? provider : '$plugin\x00$provider';

  void _cacheProviderSections(String? plugin, String provider, List<String> sections) {
    _providerSections[provider] = sections;
    if (plugin != null && plugin.isNotEmpty) {
      _providerSections[_sectionKey(plugin, provider)] = sections;
    }
  }

  void _forgetPluginSections(String pluginPath) {
    final prefix = '$pluginPath\x00';
    _providerSections.removeWhere((key, _) => key.startsWith(prefix));
  }

  int? _lookupSectionIndex(String? plugin, String? provider, String sectionName) {
    if (provider == null || provider.isEmpty) return null;
    final cached = (plugin != null && plugin.isNotEmpty ? _providerSections[_sectionKey(plugin, provider)] : null) ??
        _providerSections[provider];
    if (cached == null || cached.isEmpty) return null;
    final exact = cached.indexOf(sectionName);
    if (exact >= 0) return exact;
    final needle = sectionName.trim().toLowerCase();
    for (var i = 0; i < cached.length; i++) {
      if (cached[i].trim().toLowerCase() == needle) return i;
    }
    return null;
  }

  /// Converts SkyStream's `section` parameter (section name string, numeric string,
  /// or int) into the 0-based integer index expected by `sostk` `Service.java`.
  Future<int?> _resolveSectionIndex({
    required String? provider,
    required String? plugin,
    required Object? rawSection,
  }) async {
    if (rawSection == null) return null;
    if (rawSection is num) {
      final value = rawSection.toInt();
      return value >= 0 ? value : 0;
    }
    final text = rawSection.toString().trim();
    if (text.isEmpty) return null;
    final parsed = int.tryParse(text);
    if (parsed != null && parsed >= 0) return parsed;

    var idx = _lookupSectionIndex(plugin, provider, text);
    if (idx != null) return idx;

    // Refresh provider metadata once on cache miss (e.g. after runtime restart).
    try {
      final events = await _callArt('providers', const {});
      for (final p in _collect(events, 'provider')) {
        _normalizeProvider(p);
      }
      idx = _lookupSectionIndex(plugin, provider, text);
      if (idx != null) return idx;
    } catch (_) {
      // Fall through to safe default below.
    }

    return 0;
  }

  Map<String, dynamic> _normalizeProvider(Map<String, dynamic> raw, {String? fallbackPluginPath}) {
    final rawSections = (raw['sections'] as List?) ?? (raw['mainPage'] as List?) ?? const [];
    final sections = rawSections.map((s) => s.toString()).toList(growable: false);
    final types = (raw['types'] as List?) ?? (raw['supportedTypes'] as List?) ?? const [];
    final name = (raw['name'] ?? raw['provider'] ?? 'Unknown').toString();
    final pluginPath = (raw['plugin'] as String?) ?? fallbackPluginPath;
    _cacheProviderSections(pluginPath, name, sections);
    return {
      ...raw,
      'name': name,
      'mainUrl': (raw['mainUrl'] ?? '').toString(),
      'types': types.map((t) => t.toString()).toList(growable: false),
      'sections': sections,
      'hasMainPage': raw['hasMainPage'] is bool ? raw['hasMainPage'] as bool : sections.isNotEmpty,
    };
  }

  static List<Map<String, dynamic>> _groupSections(
    List<Map<String, dynamic>> events, {
    required String fallbackName,
  }) {
    final sections = <Map<String, dynamic>>[];
    Map<String, dynamic>? current;

    for (final ev in events) {
      final kind = ev['event'];
      if (kind == 'section') {
        current = <String, dynamic>{
          ...ev,
          'name': (ev['name'] ?? fallbackName).toString(),
          'items': <Map<String, dynamic>>[],
        };
        sections.add(current);
      } else if (kind == 'result') {
        if (current == null) {
          current = <String, dynamic>{
            'name': fallbackName,
            'items': <Map<String, dynamic>>[],
          };
          sections.add(current);
        }
        (current['items'] as List<Map<String, dynamic>>).add(ev);
      }
    }
    return sections;
  }

  static int? _coerceInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.toInt();
    }
    return null;
  }

  static double? _coerceDouble(Object? value) {
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      return double.tryParse(trimmed);
    }
    return null;
  }

  static Map<String, dynamic> _normalizeEpisode(Map<String, dynamic> raw) {
    final normalized = Map<String, dynamic>.from(raw);
    for (final key in const ['episode', 'season', 'date', 'runTime']) {
      if (normalized.containsKey(key) && normalized[key] != null) {
        final parsed = _coerceInt(normalized[key]);
        if (parsed != null) {
          normalized[key] = parsed;
        } else if (normalized[key] is String) {
          normalized.remove(key);
        }
      }
    }
    if (normalized.containsKey('score') && normalized['score'] != null) {
      final parsed = _coerceDouble(normalized['score']);
      if (parsed != null) {
        normalized['score'] = parsed;
      } else if (normalized['score'] is String) {
        normalized.remove('score');
      }
    }
    return normalized;
  }

  static Map<String, dynamic> _normalizeDetails(
    Map<String, dynamic> raw,
    List<Map<String, dynamic>> episodes,
  ) {
    final normalized = Map<String, dynamic>.from(raw);
    for (final key in const ['year', 'duration']) {
      if (normalized.containsKey(key) && normalized[key] != null) {
        final parsed = _coerceInt(normalized[key]);
        if (parsed != null) {
          normalized[key] = parsed;
        } else if (normalized[key] is String) {
          normalized.remove(key);
        }
      }
    }
    if (normalized.containsKey('score') && normalized['score'] != null) {
      final parsed = _coerceDouble(normalized['score']);
      if (parsed != null) {
        normalized['score'] = parsed;
      } else if (normalized['score'] is String) {
        normalized.remove('score');
      }
    }
    final trailers = <Map<String, dynamic>>[];
    final rawTrailers = normalized['trailers'];
    if (rawTrailers is List) {
      for (final entry in rawTrailers) {
        if (entry is String && entry.trim().isNotEmpty) {
          trailers.add({'url': entry.trim(), 'raw': false});
        } else if (entry is Map) {
          trailers.add(Map<String, dynamic>.from(entry));
        }
      }
    }

    return {
      ...normalized,
      'episodes': episodes.map(_normalizeEpisode).toList(growable: false),
      if (normalized['seasonNames'] == null && normalized['seasons'] != null)
        'seasonNames': normalized['seasons'],
      if (rawTrailers != null) 'trailers': trailers,
    };
  }

  static Map<String, dynamic> _normalizeLink(Map<String, dynamic> raw) {
    final type = raw['type'] ??
        raw['linkType'] ??
        (raw['isM3u8'] == true ? 'M3U8' : (raw['isDash'] == true ? 'DASH' : null));
    final quality = raw.containsKey('quality') && raw['quality'] != null
        ? _coerceInt(raw['quality'])
        : null;
    return {
      ...raw,
      if (type != null) 'type': type.toString(),
      if (raw.containsKey('quality') && quality != null) 'quality': quality,
    };
  }

  static List<Map<String, dynamic>> _collect(List<Map<String, dynamic>> events, String type) =>
      events.where((e) => e['event'] == type).toList(growable: false);

  static Map<String, dynamic>? _lastOf(List<Map<String, dynamic>> events, String type) {
    for (var i = events.length - 1; i >= 0; i--) {
      if (events[i]['event'] == type) return events[i];
    }
    return null;
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _idleTimer?.cancel();
    _idleTimer = null;
    await _closeProcess();
    await _stdoutSub.cancel();
    await _events.close();
  }
}

class _ArtRequestBucket {
  _ArtRequestBucket({this.allowEmpty = false});
  final bool allowEmpty;
  final events = <Map<String, dynamic>>[];
  final completer = Completer<List<Map<String, dynamic>>>();
  String? lastError;
}

class _ArtError implements Exception {
  _ArtError(this.type, this.message);
  final String type;
  final String message;
}
