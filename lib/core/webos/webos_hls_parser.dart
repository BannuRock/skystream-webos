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

/// Extracts audio-type and language tags from Torrentio/add-on/plugin source text
/// (e.g. `Multi Audio`, `Dual Audio`, `English`, `Hindi`, `Telugu`, `Japanese`).
List<String> extractSourceAudioTags(String text) {
  if (text.trim().isEmpty) return const [];
  final tags = <String>[];
  void add(String label) {
    if (!tags.contains(label)) tags.add(label);
  }

  if (RegExp(r'\bmulti[\s._-]*audio\b|\bmulti[\s._-]*lang|\bmulti\b', caseSensitive: false).hasMatch(text)) {
    add('Multi Audio');
  }
  if (RegExp(r'\bdual[\s._-]*audio\b|\bdual\b', caseSensitive: false).hasMatch(text)) {
    add('Dual Audio');
  }
  if (RegExp(r'\bdub(?:bed)?\b', caseSensitive: false).hasMatch(text)) {
    add('Dubbed');
  }
  if (RegExp(r'\besub(?:s)?\b|\bsub(?:bed|titles?)?\b', caseSensitive: false).hasMatch(text)) {
    add('Subbed');
  }

  const patterns = <String, String>{
    r'🇬🇧|🇺🇸|\benglish\b|\beng\b': 'English',
    r'🇮🇳|\bhindi\b|\bhin\b': 'Hindi',
    r'\btelugu\b|\btel\b': 'Telugu',
    r'\btamil\b|\btam\b': 'Tamil',
    r'\bmalayalam\b|\bmal\b': 'Malayalam',
    r'\bkannada\b|\bkan\b': 'Kannada',
    r'🇯🇵|\bjapanese\b|\bjpn\b|\bjap\b': 'Japanese',
    r'🇰🇷|\bkorean\b|\bkor\b': 'Korean',
    r'🇪🇸|🇲🇽|\bspanish\b|\besp\b|\bspa\b|\blatino\b': 'Spanish',
    r'🇫🇷|\bfrench\b|\bfre\b|\bfra\b|\bvff\b': 'French',
    r'🇩🇪|\bgerman\b|\bger\b|\bdeu\b': 'German',
    r'🇮🇹|\bitalian\b|\bita\b': 'Italian',
    r'🇷🇺|\brussian\b|\brus\b': 'Russian',
    r'🇨🇳|\bchinese\b|\bmandarin\b|\bcantonese\b|\bchi\b': 'Chinese',
    r'🇵🇹|🇧🇷|\bportuguese\b|\bpor\b|\bpt-br\b': 'Portuguese',
    r'🇸🇦|\barabic\b|\bara\b': 'Arabic',
    r'🇹🇷|\bturkish\b|\btur\b': 'Turkish',
    r'🇵🇱|\bpolish\b|\bpol\b': 'Polish',
    r'🇧🇩|\bbengali\b|\bban\b': 'Bengali',
    r'\bpunjabi\b|\bpan\b': 'Punjabi',
  };

  for (final entry in patterns.entries) {
    if (RegExp(entry.key, caseSensitive: false).hasMatch(text)) {
      add(entry.value);
    }
  }
  return tags;
}

/// Extracts video/audio codec & HDR tags (e.g. `HEVC`, `DV`, `HDR10+`, `Atmos`, `5.1`).
List<String> extractSourceTechTags(String text) {
  if (text.trim().isEmpty) return const [];
  final tags = <String>[];
  void add(String label) {
    if (!tags.contains(label)) tags.add(label);
  }

  if (RegExp(r'\bdolby[\s._-]*vision\b|\bdovi\b|\bdv\b', caseSensitive: false).hasMatch(text)) {
    add('DV');
  }
  if (RegExp(r'\bhdr10\+', caseSensitive: false).hasMatch(text)) {
    add('HDR10+');
  } else if (RegExp(r'\bhdr\b', caseSensitive: false).hasMatch(text)) {
    add('HDR');
  }
  if (RegExp(r'\bav1\b', caseSensitive: false).hasMatch(text)) {
    add('AV1');
  } else if (RegExp(r'\bhevc\b|\bx265\b|\bh\.?265\b', caseSensitive: false).hasMatch(text)) {
    add('HEVC');
  } else if (RegExp(r'\bx264\b|\bh\.?264\b|\bavc\b', caseSensitive: false).hasMatch(text)) {
    add('H264');
  }
  if (RegExp(r'\batmos\b', caseSensitive: false).hasMatch(text)) {
    add('Atmos');
  }
  if (RegExp(r'\btruehd\b', caseSensitive: false).hasMatch(text)) {
    add('TrueHD');
  } else if (RegExp(r'\bdts[\s._-]*hd\b|\bdts\b', caseSensitive: false).hasMatch(text)) {
    add('DTS');
  } else if (RegExp(r'\beac3\b|\bddp\b|\bdd\+\b', caseSensitive: false).hasMatch(text)) {
    add('DD+');
  }
  if (RegExp(r'\b7\.1\b').hasMatch(text)) {
    add('7.1');
  } else if (RegExp(r'\b5\.1\b').hasMatch(text)) {
    add('5.1');
  }
  return tags;
}
