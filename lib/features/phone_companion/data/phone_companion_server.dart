/// Embedded local HTTP + WebSocket server for the QR / Phone Companion feature.
///
/// Serves a mobile-first remote & extension helper over home Wi-Fi, guarded by a
/// 6-digit pairing PIN generated per session via `Random.secure()`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../domain/companion_models.dart';
import 'companion_web_ui.dart';

class PhoneCompanionServer {
  PhoneCompanionServer({
    required this.uploadDirectory,
    this.deviceName = 'LG UA82 webOS TV',
    this.preferredPort = 8765,
    this.bindAddress,
  });

  /// Directory where uploaded `.cs3` plugins and `.json` backups are stored.
  final Directory uploadDirectory;
  final String deviceName;
  final int preferredPort;
  final InternetAddress? bindAddress;

  static const int maxJsonBytes = 64 * 1024;
  static const int maxUploadBytes = 25 * 1024 * 1024;
  static const int _maxLogs = 20;

  HttpServer? _server;
  String? _pin;
  String? _host;
  final _clients = <WebSocket>{};
  final _logs = <String>[];
  final _events = StreamController<CompanionEvent>.broadcast();
  final _status = StreamController<CompanionStatus>.broadcast();

  Stream<CompanionEvent> get events => _events.stream;
  Stream<CompanionStatus> get statusStream => _status.stream;

  bool get isRunning => _server != null;

  CompanionStatus get status => CompanionStatus(
        isRunning: isRunning,
        host: _host,
        port: _server?.port,
        pin: _pin,
        connectedClients: _clients.length,
        deviceName: deviceName,
        recentLogs: List.unmodifiable(_logs),
      );

  /// Starts the server, binding to [bindAddress] (or `0.0.0.0`). Falls back to an
  /// ephemeral port if [preferredPort] is already in use.
  Future<CompanionStatus> start() async {
    if (_server != null) return status;

    await uploadDirectory.create(recursive: true);
    final addr = bindAddress ?? InternetAddress.anyIPv4;
    HttpServer server;
    try {
      server = await HttpServer.bind(addr, preferredPort);
    } on SocketException {
      server = await HttpServer.bind(addr, 0);
    }

    _server = server;
    _pin = generatePin();
    _host = bindAddress?.address ?? await detectLanIpv4() ?? '127.0.0.1';
    _addLog('Server started on $_host:${server.port}');
    _emitStatus();

    unawaited(
      server.forEach(_handleRequest).catchError((Object e) {
        _addLog('Server error: $e');
        _emitStatus();
      }),
    );

    return status;
  }

  /// Generates a fresh 6-digit PIN and disconnects existing phone sockets.
  Future<CompanionStatus> regeneratePin() async {
    _pin = generatePin();
    for (final ws in List<WebSocket>.from(_clients)) {
      try {
        await ws.close(1008, 'PIN rotated');
      } catch (_) {}
    }
    _clients.clear();
    _addLog('Pairing PIN regenerated');
    _emitStatus();
    return status;
  }

  Future<void> stop() async {
    final server = _server;
    if (server == null) return;
    _server = null;
    for (final ws in List<WebSocket>.from(_clients)) {
      try {
        await ws.close(1001, 'TV helper stopped');
      } catch (_) {}
    }
    _clients.clear();
    await server.close(force: true);
    _addLog('Server stopped');
    _emitStatus();
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
    await _status.close();
  }

  static String generatePin() {
    final random = Random.secure();
    return random.nextInt(1000000).toString().padLeft(6, '0');
  }

  /// Constant-time string comparison to avoid timing leaks on the pairing PIN.
  static bool _secureEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  /// Best-effort RFC1918 LAN IPv4 address for the QR code.
  static Future<String?> detectLanIpv4() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (addr.isLinkLocal) continue;
          final ip = addr.address;
          if (ip.startsWith('192.168.') || ip.startsWith('10.') || _is172Private(ip)) {
            return ip;
          }
          fallback ??= ip;
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  static bool _is172Private(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4 || parts[0] != '172') return false;
    final second = int.tryParse(parts[1]) ?? -1;
    return second >= 16 && second <= 31;
  }

  bool _isAuthorized(HttpRequest req) {
    final activePin = _pin;
    if (activePin == null || activePin.isEmpty) return false;
    final provided =
        req.headers.value('x-companion-pin') ?? req.uri.queryParameters['pin'] ?? '';
    return _secureEquals(provided.trim(), activePin);
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final path = req.uri.path;
      if (req.method == 'GET' && (path == '/' || path == '/index.html')) {
        req.response.headers.contentType = ContentType.html;
        req.response.headers.set('X-Content-Type-Options', 'nosniff');
        req.response.write(buildCompanionHtml(deviceName: deviceName));
        await req.response.close();
        return;
      }

      if (req.method == 'GET' && path == '/api/health') {
        await _sendJson(req, HttpStatus.ok, {
          'ok': true,
          'device': deviceName,
          'connectedClients': _clients.length,
        });
        return;
      }

      if (path == '/ws') {
        await _handleWebSocket(req);
        return;
      }

      if (!_isAuthorized(req)) {
        await _sendJson(req, HttpStatus.unauthorized, {'error': 'Invalid pairing PIN'});
        return;
      }

      if (req.method == 'POST' && path == '/api/remote') {
        await _handleRemote(req);
      } else if (req.method == 'POST' && path == '/api/text') {
        await _handleText(req);
      } else if (req.method == 'POST' && path == '/api/extension') {
        await _handleExtension(req);
      } else if (req.method == 'POST' && path == '/api/upload') {
        await _handleUpload(req);
      } else if (req.method == 'POST' && path == '/api/clearance') {
        await _handleClearance(req);
      } else {
        await _sendJson(req, HttpStatus.notFound, {'error': 'Not found'});
      }
    } catch (e) {
      try {
        await _sendJson(req, HttpStatus.internalServerError, {'error': '$e'});
      } catch (_) {}
    }
  }

  Future<void> _handleWebSocket(HttpRequest req) async {
    if (!_isAuthorized(req)) {
      req.response.statusCode = HttpStatus.unauthorized;
      await req.response.close();
      return;
    }
    final ws = await WebSocketTransformer.upgrade(req);
    _clients.add(ws);
    _addLog('Phone connected (${_clients.length} active)');
    _emitStatus();

    ws.listen(
      (data) {
        if (data is! String) return;
        try {
          final json = jsonDecode(data);
          if (json is! Map<String, dynamic>) return;
          if (json['type'] == 'key') {
            final key = CompanionRemoteKey.fromWire(json['key'] as String?);
            if (key != null) {
              final event = CompanionRemoteKeyEvent(key: key, timestamp: DateTime.now());
              _emitEvent(event);
            }
          }
        } catch (_) {}
      },
      onDone: () {
        _clients.remove(ws);
        _addLog('Phone disconnected (${_clients.length} active)');
        _emitStatus();
      },
      onError: (_) {
        _clients.remove(ws);
        _emitStatus();
      },
    );
  }

  Future<void> _handleRemote(HttpRequest req) async {
    final json = await _readJsonObject(req);
    final key = CompanionRemoteKey.fromWire(json['key'] as String?);
    if (key == null) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Unknown remote key'});
      return;
    }
    _emitEvent(CompanionRemoteKeyEvent(key: key, timestamp: DateTime.now()));
    await _sendJson(req, HttpStatus.ok, {'ok': true, 'key': key.wireName});
  }

  Future<void> _handleText(HttpRequest req) async {
    final json = await _readJsonObject(req);
    final text = (json['text'] as String?) ?? '';
    final submit = json['submit'] == true;
    if (text.trim().isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Text is empty'});
      return;
    }
    _emitEvent(CompanionTextInputEvent(text: text, submit: submit, timestamp: DateTime.now()));
    await _sendJson(req, HttpStatus.ok, {'ok': true});
  }

  Future<void> _handleExtension(HttpRequest req) async {
    final json = await _readJsonObject(req);
    final type = CompanionExtensionType.fromWire(json['type'] as String?);
    final url = ((json['url'] as String?) ?? '').trim();
    if (type == null || url.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'type and url are required'});
      return;
    }
    if (!_isValidExtensionTarget(url)) {
      await _sendJson(req, HttpStatus.badRequest, {
        'error': 'Provide an http(s):// URL, cloudstreamrepo:// link, or valid shortcode',
      });
      return;
    }
    _emitEvent(
      CompanionAddExtensionEvent(type: type, urlOrShortcode: url, timestamp: DateTime.now()),
    );
    await _sendJson(req, HttpStatus.ok, {'ok': true, 'type': type.wireName, 'url': url});
  }

  Future<void> _handleUpload(HttpRequest req) async {
    final rawName = req.uri.queryParameters['filename'] ?? '';
    final cleanName = sanitizeFilename(rawName);
    final lower = cleanName.toLowerCase();
    final isCs3 = lower.endsWith('.cs3');
    final isJson = lower.endsWith('.json');
    if (!isCs3 && !isJson) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Only .cs3 and .json files are allowed'});
      return;
    }

    final bytes = await _readLimitedBytes(req, maxUploadBytes);
    if (bytes == null) {
      await _sendJson(req, HttpStatus.requestEntityTooLarge, {'error': 'File exceeds 25 MB limit'});
      return;
    }
    if (bytes.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Empty file'});
      return;
    }
    if (isCs3 && !_looksLikeZip(bytes)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Invalid .cs3 archive header'});
      return;
    }
    if (isJson) {
      try {
        jsonDecode(utf8.decode(bytes));
      } on FormatException {
        await _sendJson(req, HttpStatus.badRequest, {'error': 'Invalid JSON backup file'});
        return;
      }
    }

    final outFile = File('${uploadDirectory.path}${Platform.pathSeparator}$cleanName');
    await outFile.writeAsBytes(bytes, flush: true);
    _emitEvent(
      CompanionFileUploadEvent(
        filename: cleanName,
        savedPath: outFile.path,
        kind: isCs3 ? 'cs3' : 'backup',
        sizeBytes: bytes.length,
        timestamp: DateTime.now(),
      ),
    );
    await _sendJson(req, HttpStatus.ok, {'ok': true, 'filename': cleanName, 'bytes': bytes.length});
  }

  Future<void> _handleClearance(HttpRequest req) async {
    final json = await _readJsonObject(req);
    final url = ((json['url'] as String?) ?? '').trim();
    final rawCookies = json['cookies'];
    final ua = (json['userAgent'] as String?)?.trim();
    if (!url.startsWith('https://') && !url.startsWith('http://')) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Valid http(s) URL required'});
      return;
    }
    final cookies = parseCookieHeader(rawCookies is String ? rawCookies : '');
    if (cookies.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'No valid cookies parsed'});
      return;
    }
    _emitEvent(
      CompanionClearanceEvent(
        url: url,
        cookies: cookies,
        userAgent: ua == null || ua.isEmpty ? null : ua,
        timestamp: DateTime.now(),
      ),
    );
    await _sendJson(req, HttpStatus.ok, {'ok': true, 'cookieCount': cookies.length});
  }

  static bool _isValidExtensionTarget(String value) {
    final lower = value.toLowerCase();
    if (lower.startsWith('https://') ||
        lower.startsWith('http://') ||
        lower.startsWith('cloudstreamrepo://') ||
        lower.startsWith('stremio://')) {
      return value.length <= 2048;
    }
    // Allow shortcodes (e.g., cspr, phisher, 0094).
    return RegExp(r'^[a-zA-Z0-9._-]{2,64}$').hasMatch(value);
  }

  static String sanitizeFilename(String input) {
    final base = input.split(RegExp(r'[/\\]')).last.trim();
    final sanitized = base.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return sanitized.isEmpty ? 'upload.bin' : sanitized;
  }

  static bool _looksLikeZip(List<int> bytes) =>
      bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04;

  static Map<String, String> parseCookieHeader(String raw) {
    final out = <String, String>{};
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      final v = part.substring(idx + 1).trim();
      if (k.isNotEmpty) out[k] = v;
    }
    return out;
  }

  Future<Map<String, dynamic>> _readJsonObject(HttpRequest req) async {
    final bytes = await _readLimitedBytes(req, maxJsonBytes);
    if (bytes == null) throw const FormatException('Request body too large');
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) throw const FormatException('Expected JSON object');
    return decoded;
  }

  Future<List<int>?> _readLimitedBytes(HttpRequest req, int limit) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      if (builder.length + chunk.length > limit) return null;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<void> _sendJson(HttpRequest req, int status, Map<String, Object?> body) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    await req.response.close();
  }

  void _emitEvent(CompanionEvent event) {
    _addLog(event.toString());
    if (!_events.isClosed) _events.add(event);
    _emitStatus();
  }

  void _addLog(String entry) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    _logs.insert(0, '$hh:$mm:$ss  $entry');
    if (_logs.length > _maxLogs) _logs.removeLast();
  }

  void _emitStatus() {
    if (!_status.isClosed) _status.add(status);
  }
}
