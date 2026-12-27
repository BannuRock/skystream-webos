import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/features/phone_companion/data/phone_companion_server.dart';
import 'package:skystream/features/phone_companion/domain/companion_models.dart';

Future<HttpClientResponse> _post(
  String baseUrl,
  String path, {
  String? pin,
  Object? jsonBody,
  List<int>? rawBytes,
  String contentType = 'application/json',
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('$baseUrl$path'));
    if (pin != null) req.headers.set('X-Companion-Pin', pin);
    req.headers.set(HttpHeaders.contentTypeHeader, contentType);
    if (rawBytes != null) {
      req.add(rawBytes);
    } else if (jsonBody != null) {
      req.write(jsonEncode(jsonBody));
    }
    return await req.close();
  } finally {
    client.close(force: false);
  }
}

void main() {
  late Directory tempDir;
  late PhoneCompanionServer server;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('skystream_companion_test_');
    server = PhoneCompanionServer(
      uploadDirectory: tempDir,
      deviceName: 'LG UA82 Test TV',
      preferredPort: 0,
      bindAddress: InternetAddress.loopbackIPv4,
    );
    await server.start();
  });

  tearDown(() async {
    await server.dispose();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('serves mobile web UI and health endpoint without PIN', () async {
    final client = HttpClient();
    final htmlReq = await client.getUrl(Uri.parse('${server.status.baseUrl}/'));
    final htmlRes = await htmlReq.close();
    final html = await utf8.decodeStream(htmlRes);
    expect(htmlRes.statusCode, HttpStatus.ok);
    expect(html, contains('SkyStream TV Helper'));
    expect(html, contains('LG UA82 Test TV'));
    expect(html, isNot(contains('https://cdn')));

    final healthReq = await client.getUrl(Uri.parse('${server.status.baseUrl}/api/health'));
    final healthRes = await healthReq.close();
    final health = jsonDecode(await utf8.decodeStream(healthRes)) as Map<String, dynamic>;
    expect(healthRes.statusCode, HttpStatus.ok);
    expect(health['ok'], isTrue);
    client.close();
  });

  test('rejects unauthenticated or wrong-PIN requests', () async {
    final res = await _post(
      server.status.baseUrl!,
      '/api/remote',
      pin: '000000' == server.status.pin ? '111111' : '000000',
      jsonBody: {'key': 'up'},
    );
    expect(res.statusCode, HttpStatus.unauthorized);
    await res.drain<void>();
  });

  test('dispatches add-extension, remote key, text, and clearance events', () async {
    final events = <CompanionEvent>[];
    final sub = server.events.listen(events.add);
    final pin = server.status.pin!;
    final base = server.status.baseUrl!;

    final extRes = await _post(
      base,
      '/api/extension',
      pin: pin,
      jsonBody: {'type': 'stremio', 'url': 'https://example.com/manifest.json'},
    );
    expect(extRes.statusCode, HttpStatus.ok);
    await extRes.drain<void>();

    final repoRes = await _post(
      base,
      '/api/extension',
      pin: pin,
      jsonBody: {'type': 'cloudstream', 'url': 'cspr'},
    );
    expect(repoRes.statusCode, HttpStatus.ok);
    await repoRes.drain<void>();

    final textRes = await _post(
      base,
      '/api/text',
      pin: pin,
      jsonBody: {'text': 'Inception', 'submit': true},
    );
    expect(textRes.statusCode, HttpStatus.ok);
    await textRes.drain<void>();

    final clrRes = await _post(
      base,
      '/api/clearance',
      pin: pin,
      jsonBody: {'url': 'https://example.com', 'cookies': 'cf_clearance=abc; sid=123', 'userAgent': 'MobileUA'},
    );
    expect(clrRes.statusCode, HttpStatus.ok);
    await clrRes.drain<void>();

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events, hasLength(4));
    expect(events[0], isA<CompanionAddExtensionEvent>());
    expect((events[0] as CompanionAddExtensionEvent).type, CompanionExtensionType.stremioAddon);
    expect((events[1] as CompanionAddExtensionEvent).urlOrShortcode, 'cspr');
    expect((events[2] as CompanionTextInputEvent).submit, isTrue);
    final clr = events[3] as CompanionClearanceEvent;
    expect(clr.cookies, {'cf_clearance': 'abc', 'sid': '123'});
    expect(clr.userAgent, 'MobileUA');
    await sub.cancel();
  });

  test('streams remote keys over authenticated WebSocket', () async {
    final received = Completer<CompanionRemoteKeyEvent>();
    final sub = server.events.listen((e) {
      if (e is CompanionRemoteKeyEvent && !received.isCompleted) received.complete(e);
    });

    final wsUri = 'ws://${server.status.host}:${server.status.port}/ws?pin=${server.status.pin}';
    final ws = await WebSocket.connect(wsUri);
    ws.add(jsonEncode({'type': 'key', 'key': 'play_pause'}));
    final ev = await received.future.timeout(const Duration(seconds: 2));
    expect(ev.key, CompanionRemoteKey.playPause);
    await ws.close();
    await sub.cancel();
  });

  test('validates uploaded .cs3 ZIP magic header and sanitizes filename', () async {
    final pin = server.status.pin!;
    final base = server.status.baseUrl!;

    final badRes = await _post(
      base,
      '/api/upload?filename=../evil.cs3',
      pin: pin,
      rawBytes: utf8.encode('not-a-zip'),
      contentType: 'application/octet-stream',
    );
    expect(badRes.statusCode, HttpStatus.badRequest);
    await badRes.drain<void>();

    final events = <CompanionEvent>[];
    final sub = server.events.listen(events.add);
    final goodRes = await _post(
      base,
      '/api/upload?filename=../../SamplePlugin.cs3',
      pin: pin,
      rawBytes: [0x50, 0x4B, 0x03, 0x04, 0x00, 0x00],
      contentType: 'application/octet-stream',
    );
    expect(goodRes.statusCode, HttpStatus.ok);
    await goodRes.drain<void>();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final upload = events.single as CompanionFileUploadEvent;
    expect(upload.filename, 'SamplePlugin.cs3');
    expect(upload.kind, 'cs3');
    expect(await File(upload.savedPath).exists(), isTrue);
    await sub.cancel();
  });

  test('regenerating PIN invalidates old PIN', () async {
    final oldPin = server.status.pin!;
    final updated = await server.regeneratePin();
    expect(updated.pin, isNot(oldPin));

    final res = await _post(
      server.status.baseUrl!,
      '/api/remote',
      pin: oldPin,
      jsonBody: {'key': 'ok'},
    );
    expect(res.statusCode, HttpStatus.unauthorized);
    await res.drain<void>();
  });
}
