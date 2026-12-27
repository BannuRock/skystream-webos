/// Bridges SkyStream's `Cs3Engine` JSON-RPC protocol to `sostk/cloudstream-webos-native`'s
/// on-device `art_standalone` (`dalvikvm`) JSON-lines service protocol.
///
/// Protocol reference (`docs/runtime/service-protocol.md` in cloudstream-webos-native):
///   Start: `<rt>/lib/ld-musl-aarch64.so.1 --library-path ... <rt>/usr/bin/dalvikvm`
///          `-Xmx192m -cp <rt>/csweb/csweb-host.dex:<rt>/csweb/cloudstream.jar`
///          `org.csweb.loader.Main --serve 1 --data <dir>`
///   Events: `{"event":"ready","protocol":1}`, `provider`, `result`, `section`,
///           `details`, `episode`, `link`, `subtitle`, `dialog`, `dialog_closed`,
///           `error`, `done`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Computes SHA-256 hex digest of [path] via external tool or caller-provided callback.
typedef Sha256Provider = Future<String> Function(String path);

class WebOsArtConfig {
  const WebOsArtConfig({
    required this.runtimeDir,
    required this.dataDir,
    this.arch = 'aarch64',
    this.maxHeapMb = 192,
    this.workers = 2,
    this.idleShutdown = const Duration(minutes: 5),
  });

  /// Root directory containing `lib/ld-musl-<arch>.so.1`, `usr/bin/dalvikvm`, and `csweb/`.
  final String runtimeDir;

  /// Writable directory for plugin SharedPreferences and extracted data (e.g. `/tmp/org.skystream.webos/rt`).
  final String dataDir;

  /// Target runtime architecture (`aarch64` for LG UA82 / modern 64-bit webOS, `armv7` for legacy).
  final String arch;

  /// Heap cap tuned for 2 GB RAM TVs like LG UA82 (webOS 26).
  final int maxHeapMb;
  final int workers;

  /// Stops the ART child process after inactivity so TV RAM is reclaimed when watching Stremio/JS sources.
  final Duration idleShutdown;

  String get muslLoader => '$runtimeDir/lib/ld-musl-$arch.so.1';
  String get libraryPath => '$runtimeDir/lib:$runtimeDir/usr/lib';
  String get dalvikVm => '$runtimeDir/usr/bin/dalvikvm';
  String get classpath => '$runtimeDir/csweb/csweb-host.dex:$runtimeDir/csweb/cloudstream.jar';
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
  }) : _sha256 = sha256Provider {
    _stdoutSub = stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onStreamClosed);
  }

  final void Function(String line) _writeLine;
  final Future<void> Function() _closeProcess;
  final Sha256Provider _sha256;
  late final StreamSubscription<String> _stdoutSub;

  final _events = StreamController<String>.broadcast();
  final _pending = <String, _ArtRequestBucket>{};
  final _ready = Completer<void>();
  bool _closing = false;
  bool _closed = false;
  int _seq = 0;

  bool get isRunning => !_closing && !_closed;
  Future<void> get ready => _ready.future;
  Stream<String> get events => _events.stream;

  /// Launches the bundled `art_standalone` runtime via its musl loader.
  static Future<WebOsArtTransport> start(
    WebOsArtConfig config, {
    required Sha256Provider sha256Provider,
    Duration readyTimeout = const Duration(seconds: 20),
  }) async {
    await Directory(config.dataDir).create(recursive: true);
    final process = await Process.start(config.muslLoader, [
      '--library-path',
      config.libraryPath,
      config.dalvikVm,
      '-Xmx${config.maxHeapMb}m',
      '-cp',
      config.classpath,
      'org.csweb.loader.Main',
      '--serve',
      '1',
      '--data',
      config.dataDir,
      '--workers',
      '${config.workers}',
    ]);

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
  }) =>
      WebOsArtTransport._(
        stdout: stdout,
        writeLine: writeLine,
        closeProcess: closeProcess ?? () async {},
        sha256Provider: sha256Provider ?? (_) async => '0' * 64,
      );

  /// Sends a SkyStream `Cs3Engine` JSON request and returns a `Cs3Engine` JSON response.
  Future<String> send(int id, String rawRequest) async {
    if (!isRunning) throw StateError('webOS ART runtime is stopped');
    final req = jsonDecode(rawRequest) as Map<String, dynamic>;
    final method = req['method'] as String;
    final params = (req['params'] as Map<String, dynamic>?) ?? const {};

    try {
      final result = await _dispatch(method, params);
      return jsonEncode({'id': id, 'result': result});
    } on _ArtError catch (e) {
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
        return {
          'providers': _collect(events, 'provider'),
          'loaded': _lastOf(events, 'loaded'),
          'settings': _collect(events, 'settings'),
        };

      case 'unloadPlugin':
        await _callArt('unload', {'plugin': params['path']});
        return {'ok': true};

      case 'providers':
        final events = await _callArt('providers', const {});
        return _collect(events, 'provider');

      case 'mainPage':
        final events = await _callArt('mainpage', {
          'provider': params['provider'],
          if (params['page'] != null) 'page': params['page'],
          if (params['section'] != null) 'section': params['section'],
          if (params['plugin'] != null) 'plugin': params['plugin'],
        });
        return {
          'section': _lastOf(events, 'section'),
          'items': _collect(events, 'result'),
        };

      case 'search':
        final events = await _callArt('search', {
          if (params['provider'] != null) 'provider': params['provider'],
          if (params['plugin'] != null) 'plugin': params['plugin'],
          'query': params['query'] ?? '',
        });
        return {'items': _collect(events, 'result')};

      case 'load':
        final events = await _callArt('details', {
          if (params['provider'] != null) 'provider': params['provider'],
          if (params['plugin'] != null) 'plugin': params['plugin'],
          'url': params['url'],
        });
        return {
          'details': _lastOf(events, 'details'),
          'episodes': _collect(events, 'episode'),
        };

      case 'loadLinks':
        final events = await _callArt('links', {
          if (params['provider'] != null) 'provider': params['provider'],
          if (params['plugin'] != null) 'plugin': params['plugin'],
          'url': params['data'],
          'withHeaders': true,
        });
        return {
          'links': _collect(events, 'link'),
          'subtitles': _collect(events, 'subtitle'),
        };

      case 'setRepositories':
      case 'setLanguage':
      case 'setClearances':
        // Handled natively in Dart/companion layer on webOS.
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
        final sha = (params['sha256'] as String?) ?? await _sha256(path);
        final events = await _callArt('load', {'plugin': path, 'sha256': sha});
        return {'providers': _collect(events, 'provider')};

      default:
        throw _ArtError('UnsupportedMethod', 'Method "$method" is not supported on webOS ART runtime');
    }
  }

  String _nextId() => 'r${++_seq}';

  Future<List<Map<String, dynamic>>> _callArt(String op, Map<String, Object?> fields) {
    final id = _nextId();
    final bucket = _ArtRequestBucket();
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
        if (decoded['ok'] == true) {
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
    final err = _ArtError('RuntimeExited', 'webOS ART process terminated');
    for (final bucket in _pending.values) {
      if (!bucket.completer.isCompleted) bucket.completer.completeError(err);
    }
    _pending.clear();
    if (!_ready.isCompleted) _ready.completeError(err);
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
    await _closeProcess();
    await _stdoutSub.cancel();
    await _events.close();
  }
}

class _ArtRequestBucket {
  final events = <Map<String, dynamic>>[];
  final completer = Completer<List<Map<String, dynamic>>>();
  String? lastError;
}

class _ArtError implements Exception {
  _ArtError(this.type, this.message);
  final String type;
  final String message;
}
