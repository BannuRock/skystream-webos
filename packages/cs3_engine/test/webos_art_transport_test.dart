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
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'provider',
              'id': id,
              'name': 'TamilMV',
              'plugin': '/p.cs3',
              'mainUrl': 'https://example.org',
              'supportedTypes': ['Movie', 'TvSeries'],
              'mainPage': ['Latest Releases', 'Top Rated Indian Movies'],
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'loaded', 'id': id, 'providers': 1, 'settings': true})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'mainpage':
            expect(msg['section'], isA<int>());
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'section',
              'id': id,
              'name': 'Top Rated Indian Movies',
              'index': msg['section'],
              'page': 1,
              'hasNext': true,
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'result',
              'id': id,
              'name': 'Sample Film',
              'url': '/film/1',
              'type': 'Movie',
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'search':
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'result', 'id': id, 'name': 'Sherlock'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'details':
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'details',
              'id': id,
              'name': 'Show Title',
              'type': 'TvSeries',
              'plot': 'Plot summary',
              'seasons': [
                {'season': 1, 'name': 'Season One'},
              ],
              'trailers': ['https://youtube.com/watch?v=abc'],
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'episode',
              'id': id,
              'name': 'Pilot',
              'season': 1,
              'episode': 1,
              'data': 'ep-1-data',
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'links':
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'link',
              'id': id,
              'name': 'Server 1',
              'url': 'https://s/v.m3u8',
              'linkType': 'M3U8',
              'quality': 400,
              'headers': {'Referer': 'https://example.org/'},
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'subtitle', 'id': id, 'url': 'https://s/en.vtt', 'lang': 'English'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'unload':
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
    expect(loaded['result']['hasSettings'], isTrue);
    final loadedProvider = (loaded['result']['providers'] as List).single as Map<String, dynamic>;
    expect(loadedProvider['name'], 'TamilMV');
    expect(loadedProvider['sections'], ['Latest Releases', 'Top Rated Indian Movies']);

    final mainPage = jsonDecode(
      await transport.send(
        3,
        jsonEncode({
          'id': 3,
          'method': 'mainPage',
          'params': {
            'provider': 'TamilMV',
            'plugin': '/p.cs3',
            'section': 'Top Rated Indian Movies',
            'page': 1,
          },
        }),
      ),
    ) as Map<String, dynamic>;
    final mainPageReq = written.firstWhere((m) => m['op'] == 'mainpage');
    expect(mainPageReq['section'], 1);
    final sections = mainPage['result']['sections'] as List;
    expect(sections, hasLength(1));
    expect((sections.single as Map)['name'], 'Top Rated Indian Movies');
    expect(((sections.single as Map)['items'] as List).single['name'], 'Sample Film');

    final searched = jsonDecode(
      await transport.send(
        4,
        jsonEncode({'id': 4, 'method': 'search', 'params': {'provider': 'TamilMV', 'query': 'Sherlock'}}),
      ),
    ) as Map<String, dynamic>;
    expect((searched['result']['items'] as List).single['name'], 'Sherlock');

    final details = jsonDecode(
      await transport.send(
        5,
        jsonEncode({'id': 5, 'method': 'load', 'params': {'provider': 'TamilMV', 'url': '/show/1'}}),
      ),
    ) as Map<String, dynamic>;
    final detailsReq = written.firstWhere((m) => m['op'] == 'details');
    expect(detailsReq['limit'], 200);
    expect(details['result']['name'], 'Show Title');
    expect((details['result']['episodes'] as List).single['data'], 'ep-1-data');
    expect((details['result']['seasonNames'] as List).single['name'], 'Season One');
    expect((details['result']['trailers'] as List).single['url'], 'https://youtube.com/watch?v=abc');

    final links = jsonDecode(
      await transport.send(
        6,
        jsonEncode({'id': 6, 'method': 'loadLinks', 'params': {'provider': 'TamilMV', 'data': 'ep-1-data'}}),
      ),
    ) as Map<String, dynamic>;
    final firstLink = (links['result']['links'] as List).single as Map<String, dynamic>;
    expect(firstLink['url'], 'https://s/v.m3u8');
    expect(firstLink['type'], 'M3U8');
    expect((links['result']['subtitles'] as List).single['url'], 'https://s/en.vtt');
    expect(written.last['withHeaders'], isTrue);

    final reloaded = jsonDecode(
      await transport.send(7, jsonEncode({'id': 7, 'method': 'reloadPlugin', 'params': {'path': '/p.cs3'}})),
    ) as Map<String, dynamic>;
    expect(reloaded['result']['hasSettings'], isTrue);
    expect((reloaded['result']['providers'] as List).single['sections'], ['Latest Releases', 'Top Rated Indian Movies']);

    await transport.close();
    await stdoutCtrl.close();
  });

  test('refreshes providers on section cache miss and handles empty responses without error', () async {
    final stdoutCtrl = StreamController<List<int>>();
    final ops = <String>[];
    int? sentSection;

    final transport = WebOsArtTransport.fromStreams(
      stdout: stdoutCtrl.stream,
      writeLine: (line) {
        final msg = jsonDecode(line) as Map<String, dynamic>;
        final id = msg['id'];
        ops.add(msg['op'] as String);
        switch (msg['op']) {
          case 'providers':
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'provider',
              'id': id,
              'name': 'Rogmovies',
              'plugin': '/rog.cs3',
              'mainPage': ['Home', 'Trending'],
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'mainpage':
            sentSection = msg['section'] as int?;
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'empty', 'id': id, 'kind': 'result'})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': false})}\n'));
          case 'links':
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'links_returned', 'id': id, 'count': 0})}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': false})}\n'));
        }
      },
    );

    stdoutCtrl.add(utf8.encode('{"event":"ready","protocol":1}\n'));
    await transport.ready;

    final mainPage = jsonDecode(
      await transport.send(
        1,
        jsonEncode({'id': 1, 'method': 'mainPage', 'params': {'provider': 'Rogmovies', 'plugin': '/rog.cs3', 'section': 'Trending'}}),
      ),
    ) as Map<String, dynamic>;
    expect(ops, ['providers', 'mainpage']);
    expect(sentSection, 1);
    expect(mainPage['result']['sections'], isEmpty);

    final links = jsonDecode(
      await transport.send(
        2,
        jsonEncode({'id': 2, 'method': 'loadLinks', 'params': {'provider': 'Rogmovies', 'data': 'ep1'}}),
      ),
    ) as Map<String, dynamic>;
    expect(links['result']['links'], isEmpty);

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

  test('normalizes string-typed numeric fields in details, episodes, and links', () async {
    final stdoutCtrl = StreamController<List<int>>();
    final transport = WebOsArtTransport.fromStreams(
      stdout: stdoutCtrl.stream,
      writeLine: (line) {
        final msg = jsonDecode(line) as Map<String, dynamic>;
        final id = msg['id'];
        switch (msg['op']) {
          case 'details':
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'details',
              'id': id,
              'name': 'Spider-Man: Brand New Day',
              'year': '2026',
              'score': '8.4',
              'duration': '142',
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'episode',
              'id': id,
              'name': 'Ep 1',
              'data': 'ep-data',
              'episode': '1',
              'season': '2',
              'date': '1700000000000',
              'score': '9.1',
              'runTime': '45',
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
          case 'links':
            stdoutCtrl.add(utf8.encode('${jsonEncode({
              'event': 'link',
              'id': id,
              'url': 'https://cdn.example/video.m3u8',
              'quality': '1080',
              'isM3u8': true,
            })}\n'));
            stdoutCtrl.add(utf8.encode('${jsonEncode({'event': 'done', 'id': id, 'ok': true})}\n'));
        }
      },
    );

    stdoutCtrl.add(utf8.encode('{"event":"ready","protocol":1}\n'));
    await transport.ready;

    final details = jsonDecode(
      await transport.send(1, jsonEncode({'id': 1, 'method': 'load', 'params': {'url': 'u'}})),
    ) as Map<String, dynamic>;
    final d = details['result'] as Map<String, dynamic>;
    expect(d['year'], 2026);
    expect(d['score'], 8.4);
    expect(d['duration'], 142);
    final ep = (d['episodes'] as List).single as Map<String, dynamic>;
    expect(ep['episode'], 1);
    expect(ep['season'], 2);
    expect(ep['date'], 1700000000000);
    expect(ep['score'], 9.1);
    expect(ep['runTime'], 45);

    final links = jsonDecode(
      await transport.send(2, jsonEncode({'id': 2, 'method': 'loadLinks', 'params': {'data': 'ep-data'}})),
    ) as Map<String, dynamic>;
    final link = (links['result']['links'] as List).single as Map<String, dynamic>;
    expect(link['quality'], 1080);
    expect(link['type'], 'M3U8');

    await transport.close();
    await stdoutCtrl.close();
  });

  test('shuts down idle ART transport after idleShutdown elapses', () async {
    final stdoutCtrl = StreamController<List<int>>();
    var closed = false;
    final transport = WebOsArtTransport.fromStreams(
      stdout: stdoutCtrl.stream,
      writeLine: (_) {},
      closeProcess: () async => closed = true,
      idleShutdown: const Duration(milliseconds: 50),
    );

    stdoutCtrl.add(utf8.encode('{"event":"ready","protocol":1}\n'));
    await transport.ready;
    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(closed, isTrue);
    expect(transport.isRunning, isFalse);
    await stdoutCtrl.close();
  });
}
