import 'dart:async';
import 'dart:convert';

import 'package:cs3_engine/webos_art_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('translates Cs3Engine requests to sostk ART JSON-lines protocol', () async {
    final stdoutCtrl = StreamController<List<int>>();
    final written = <Map<String, dynamic>>[];

    final transport = WebOsArtTransport.fromStreams(
      stdout: stdoutCtrl.stream,
      writeLine: (line) {
        final msg = jsonDecode(line) as Map<String, dynamic>;
        written.add(msg);
        final id = msg['id'];
        switch (msg['op']) {
          case 'load':
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'provider', 'id': id, 'name': 'LibriVox'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'loaded', 'id': id, 'providers': 1})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'search':
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'result', 'id': id, 'name': 'Sherlock'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'links':
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'link', 'id': id, 'url': 'https://s/v.m3u8'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'subtitle', 'id': id, 'url': 'https://s/en.vtt'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
        }
      },
      sha256Provider: (_) async => 'deadbeef',
    );

    stdoutCtrl.add(utf8.encode('{"event":"ready","protocol":1}\n'));
    await transport.ready;

    final hello = jsonDecode(
      await transport.send(1, jsonEncode({'id': 1, 'method': 'hello', 'params': {}})),
    ) as Map<String, dynamic>;
    expect(hello['result']['engine'], 'webos-art');

    final loaded = jsonDecode(
      await transport.send(2, jsonEncode({'id': 2, 'method': 'loadPlugin', 'params': {'path': '/p.cs3'}})),
    ) as Map<String, dynamic>;
    expect(written.first['op'], 'load');
    expect(written.first['sha256'], 'deadbeef');
    expect((loaded['result']['providers'] as List).single['name'], 'LibriVox');

    final searched = jsonDecode(
      await transport.send(
        3,
        jsonEncode({'id': 3, 'method': 'search', 'params': {'provider': 'LibriVox', 'query': 'Sherlock'}}),
      ),
    ) as Map<String, dynamic>;
    expect((searched['result']['items'] as List).single['name'], 'Sherlock');

    final links = jsonDecode(
      await transport.send(
        4,
        jsonEncode({'id': 4, 'method': 'loadLinks', 'params': {'provider': 'LibriVox', 'data': 'ep1'}}),
      ),
    ) as Map<String, dynamic>;
    expect((links['result']['links'] as List).single['url'], 'https://s/v.m3u8');
    expect((links['result']['subtitles'] as List).single['url'], 'https://s/en.vtt');
    expect(written.last['withHeaders'], isTrue);

    await transport.close();
    await stdoutCtrl.close();
  });

  test('propagates ART error events as Cs3Engine error responses', () async {
    final stdoutCtrl = StreamController<List<int>>();
    final transport = WebOsArtTransport.fromStreams(
      stdout: stdoutCtrl.stream,
      writeLine: (line) {
        final msg = jsonDecode(line) as Map<String, dynamic>;
        final id = msg['id'];
        stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'error', 'id': id, 'message': 'DEX load failed'})}\n'));
        stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': false})}\n'));
      },
    );

    stdoutCtrl.add(utf8.encode('{"event":"ready","protocol":1}\n'));
    await transport.ready;

    final resp = jsonDecode(
      await transport.send(1, jsonEncode({'id': 1, 'method': 'loadPlugin', 'params': {'path': '/bad.cs3'}})),
    ) as Map<String, dynamic>;
    expect(resp['error']['type'], 'ArtRuntimeError');
    expect(resp['error']['message'], 'DEX load failed');

    await transport.close();
    await stdoutCtrl.close();
  });
}
