import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/webos/webos_challenge_fallback.dart';
import 'package:skystream/core/webos/webos_hls_parser.dart';
import 'package:skystream/core/webos/webos_platform.dart';
import 'package:skystream/core/webos/webos_remote_keys.dart';
import 'package:skystream/core/webos/webos_video_player_bridge.dart';
import 'package:skystream/features/phone_companion/domain/companion_models.dart';

void main() {
  test('LG UA82 profile is configured as TV with 2GB RAM and no rotation', () {
    expect(webOsUa82Profile.isTv, isTrue);
    expect(webOsUa82Profile.physicalRamMb, 2048);
    expect(webOsUa82Profile.obeysOrientationRequests, isFalse);
  });

  test('maps LG Magic Remote hardware key codes and Flutter LogicalKeyboardKeys', () {
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.back), CompanionRemoteKey.back);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.stop), CompanionRemoteKey.back);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.ok), CompanionRemoteKey.ok);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.play), CompanionRemoteKey.playPause);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.pause), CompanionRemoteKey.playPause);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.rewind), CompanionRemoteKey.seekBack);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.fastForward), CompanionRemoteKey.seekForward);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.red), CompanionRemoteKey.subtitles);
    expect(WebOsRemoteKeys.toRemoteKey(WebOsRemoteKeys.green), CompanionRemoteKey.audioTrack);
    expect(WebOsRemoteKeys.toRemoteKey(9999), isNull);

    expect(WebOsRemoteKeys.isBackKey(LogicalKeyboardKey.goBack), isTrue);
    expect(WebOsRemoteKeys.isBackKey(LogicalKeyboardKey.escape), isTrue);
    expect(WebOsRemoteKeys.isBackKey(LogicalKeyboardKey.browserBack), isTrue);
    expect(WebOsRemoteKeys.isBackKey(LogicalKeyboardKey.mediaStop), isTrue);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.mediaPlayPause), CompanionRemoteKey.playPause);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.mediaPlay), CompanionRemoteKey.playPause);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.mediaPause), CompanionRemoteKey.playPause);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.mediaRewind), CompanionRemoteKey.seekBack);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.mediaFastForward), CompanionRemoteKey.seekForward);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.select), CompanionRemoteKey.ok);
    expect(WebOsRemoteKeys.fromLogicalKey(LogicalKeyboardKey.enter), CompanionRemoteKey.ok);
    expect(WebOsRemoteKeys.fromLogicalKey(const LogicalKeyboardKey(WebOsRemoteKeys.back)), CompanionRemoteKey.back);
  });

  test('WebOsVideoPlayerBridge proxies streams with headers and enforces 5-pipeline cap', () async {
    final bridge = WebOsVideoPlayerBridge(
      maxConcurrentPipelines: 5,
      proxyBuilder: (url, headers) async =>
          'http://127.0.0.1:9999/proxy?u=${Uri.encodeComponent(url)}&ref=${headers['Referer']}',
    );

    final direct = await bridge.resolvePlayableUrl('https://cdn.example/a.m3u8');
    expect(direct.usedHeaderProxy, isFalse);
    expect(direct.playableUrl, 'https://cdn.example/a.m3u8');

    final proxied = await bridge.resolvePlayableUrl(
      'https://cdn.example/b.m3u8',
      headers: {'Referer': 'https://site.example/', 'Empty': '   '},
    );
    expect(proxied.usedHeaderProxy, isTrue);
    expect(proxied.playableUrl, contains('127.0.0.1:9999/proxy'));

    for (var i = 1; i <= 5; i++) {
      expect(bridge.registerPipeline('p$i'), isEmpty);
    }
    expect(bridge.registerPipeline('p6'), ['p1']);
    expect(bridge.activePipelineCount, 5);

    expect(
      await bridge.safeSetVolume(() async => throw Exception('unsupported on webOS')),
      isFalse,
    );
    expect(await bridge.safeSetVolume(() async {}), isTrue);
  });

  test('WebOsChallengeFallback builds clear Phone Helper prompt', () {
    const fallback = WebOsChallengeFallback(phoneHelperBaseUrl: 'http://192.168.1.42:8765');
    final req = fallback.buildFallback('https://example.com');
    expect(req.userMessage, contains('http://192.168.1.42:8765'));
    expect(req.userMessage, contains('Tools tab'));
  });

  test('parseWebOsHlsMaster extracts sorted quality variants and audio tracks', () {
    const master = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",LANGUAGE="en",DEFAULT=YES,URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Japanese",LANGUAGE="ja",URI="audio/ja.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=854x480,AUDIO="aud"
480p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,AUDIO="aud"
1080p-low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,AUDIO="aud"
1080p-high/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2800000,RESOLUTION=1280x720,AUDIO="aud"
720p/index.m3u8
''';
    final info = parseWebOsHlsMaster(master, 'https://cdn.example/master/playlist.m3u8');
    expect(info.variants.map((v) => v.label).toList(), ['1080p', '720p', '480p']);
    // Highest bitrate 1080p variant is kept.
    expect(info.variants.first.url, 'https://cdn.example/master/1080p-high/index.m3u8');
    expect(info.audioTracks.length, 2);
    expect(info.audioTracks.first.name, 'English');
    expect(info.audioTracks.first.isDefault, isTrue);
    expect(info.audioTracks.last.uri, 'https://cdn.example/master/audio/ja.m3u8');
  });

  test('detects HLS and torrent stream URLs accurately', () {
    expect(isWebOsHlsUrl('https://cdn.example/video.m3u8?token=1'), isTrue);
    expect(isWebOsHlsUrl('https://cdn.example/video.mp4'), isFalse);
    expect(isTorrentStreamUrl('magnet:?xt=urn:btih:49c75d6efc47c2da219e53452a289101d0b43d71'), isTrue);
    expect(isTorrentStreamUrl('https://example.com/movie.torrent?dl=1'), isTrue);
    expect(isTorrentStreamUrl('https://cdn.example/movie.mkv'), isFalse);
  });

  test('extracts audio language and codec/HDR tags from Torrentio-style text', () {
    const torrentio = 'Torrentio 1080p · One.Punch.Man.S01E01.Dual.Audio.Hindi.English.1080p.HEVC.10bit.EAC3.5.1.HDR10+ 🇮🇳 🇬🇧';
    final audio = extractSourceAudioTags(torrentio);
    expect(audio, containsAll(['Dual Audio', 'English', 'Hindi']));
    final tech = extractSourceTechTags(torrentio);
    expect(tech, containsAll(['HDR10+', 'HEVC', 'DD+', '5.1']));

    expect(extractSourceAudioTags('Multi-Audio Japanese Telugu Tamil'), containsAll(['Multi Audio', 'Japanese', 'Telugu', 'Tamil']));
    expect(extractSourceTechTags('Dolby Vision AV1 Atmos 7.1'), containsAll(['DV', 'AV1', 'Atmos', '7.1']));
  });
}
