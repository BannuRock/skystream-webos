/// Pure-Dart HLS master playlist helpers for the LG webOS player.
///
/// Extracts playable quality variant URLs (`#EXT-X-STREAM-INF`) and alternate
/// audio renditions (`#EXT-X-MEDIA:TYPE=AUDIO`) so the webOS player can offer
/// Quality and Audio pickers on top of `video_player_webos`.
library;

import '../network/link_probe_service.dart' show resolutionLabelFor;

class WebOsHlsVariant {
  const WebOsHlsVariant({
    required this.url,
    required this.label,
    this.height,
    this.width,
    this.bandwidth,
    this.audioGroupId,
  });

  final String url;
  final String label;
  final int? height;
  final int? width;
  final int? bandwidth;
  final String? audioGroupId;
}

class WebOsHlsAudioTrack {
  const WebOsHlsAudioTrack({
    required this.groupId,
    required this.name,
    this.language,
    this.uri,
    this.isDefault = false,
  });

  final String groupId;
  final String name;
  final String? language;
  final String? uri;
  final bool isDefault;
}

class WebOsHlsMasterInfo {
  const WebOsHlsMasterInfo({
    this.variants = const [],
    this.audioTracks = const [],
  });

  final List<WebOsHlsVariant> variants;
  final List<WebOsHlsAudioTrack> audioTracks;

  bool get isEmpty => variants.isEmpty && audioTracks.isEmpty;
}

final _resRe = RegExp(r'RESOLUTION=(\d+)x(\d+)');
final _bwRe = RegExp(r'(?<![-A-Z])BANDWIDTH=(\d+)');
final _audioGroupRe = RegExp(r'AUDIO="([^"]+)"');
final _groupIdRe = RegExp(r'GROUP-ID="([^"]+)"');
final _nameRe = RegExp(r'NAME="([^"]+)"');
final _langRe = RegExp(r'LANGUAGE="([^"]+)"');
final _uriRe = RegExp(r'URI="([^"]+)"');
final _defaultRe = RegExp(r'DEFAULT=YES');

/// Returns true when [url] looks like an HLS playlist.
bool isWebOsHlsUrl(String url) {
  final lower = url.toLowerCase();
  return lower.contains('.m3u8') || lower.contains('m3u8');
}

/// Returns true when [url] is a torrent/magnet link.
bool isTorrentStreamUrl(String url) {
  final lower = url.trim().toLowerCase();
  return lower.startsWith('magnet:') ||
      RegExp(r'\.torrent(\?|$)').hasMatch(lower);
}

/// Parses an HLS master playlist string relative to [masterUrl].
///
/// Deduplicates variants by resolution height (keeping highest bitrate per height)
/// and sorts tallest-first.
WebOsHlsMasterInfo parseWebOsHlsMaster(String playlist, String masterUrl) {
  final baseUri = Uri.tryParse(masterUrl);
  if (baseUri == null || !playlist.contains('#EXTM3U')) {
    return const WebOsHlsMasterInfo();
  }

  final lines = playlist
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .toList(growable: false);
  final rawVariants = <WebOsHlsVariant>[];
  final audioTracks = <WebOsHlsAudioTrack>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.startsWith('#EXT-X-MEDIA:') && line.contains('TYPE=AUDIO')) {
      final groupId = _groupIdRe.firstMatch(line)?.group(1) ?? '';
      final name = _nameRe.firstMatch(line)?.group(1) ?? 'Audio';
      final lang = _langRe.firstMatch(line)?.group(1);
      final rawUri = _uriRe.firstMatch(line)?.group(1);
      final resolvedUri = rawUri == null ? null : _resolveUri(baseUri, rawUri);
      audioTracks.add(
        WebOsHlsAudioTrack(
          groupId: groupId,
          name: name,
          language: lang,
          uri: resolvedUri,
          isDefault: _defaultRe.hasMatch(line),
        ),
      );
      continue;
    }

    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
    // Find the next non-empty, non-comment line as the variant URI.
    String? nextUri;
    for (var j = i + 1; j < lines.length; j++) {
      final candidate = lines[j];
      if (candidate.isEmpty) continue;
      if (candidate.startsWith('#')) {
        if (candidate.startsWith('#EXT-X-STREAM-INF:')) break;
        continue;
      }
      nextUri = candidate;
      i = j;
      break;
    }
    if (nextUri == null) continue;

    final resolvedUrl = _resolveUri(baseUri, nextUri);
    if (resolvedUrl == null) continue;

    final res = _resRe.firstMatch(line);
    final width = res == null ? null : int.tryParse(res.group(1)!);
    final height = res == null ? null : int.tryParse(res.group(2)!);
    final bw = int.tryParse(_bwRe.firstMatch(line)?.group(1) ?? '');
    final audioGroup = _audioGroupRe.firstMatch(line)?.group(1);

    final label = height != null && height > 0
        ? resolutionLabelFor(height)
        : (bw != null && bw > 0
            ? '${(bw / 1000000).toStringAsFixed(1)} Mbps'
            : 'Variant');

    rawVariants.add(
      WebOsHlsVariant(
        url: resolvedUrl,
        label: label,
        height: height,
        width: width,
        bandwidth: bw,
        audioGroupId: audioGroup,
      ),
    );
  }

  // Deduplicate by height (keeping highest bandwidth per height).
  final byHeight = <int, WebOsHlsVariant>{};
  final noHeight = <WebOsHlsVariant>[];
  for (final v in rawVariants) {
    final h = v.height;
    if (h == null || h <= 0) {
      noHeight.add(v);
      continue;
    }
    final existing = byHeight[h];
    if (existing == null || (v.bandwidth ?? 0) > (existing.bandwidth ?? 0)) {
      byHeight[h] = v;
    }
  }

  final sorted = byHeight.values.toList()
    ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
  sorted.addAll(noHeight);

  return WebOsHlsMasterInfo(
    variants: sorted,
    audioTracks: audioTracks,
  );
}

String? _resolveUri(Uri base, String raw) {
  try {
    return base.resolve(raw).toString();
  } catch (_) {
    return null;
  }
}
