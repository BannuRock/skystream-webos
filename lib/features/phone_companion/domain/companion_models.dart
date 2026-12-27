/// Domain models for the SkyStream TV QR / Phone Companion feature.
library;

enum CompanionExtensionType {
  cloudstreamRepo('cloudstream', 'CloudStream Repo (.cs3)'),
  skystreamRepo('skystream', 'SkyStream JS Repo'),
  nuvioRepo('nuvio', 'Nuvio Repo'),
  stremioAddon('stremio', 'Stremio Add-on');

  const CompanionExtensionType(this.wireName, this.label);

  final String wireName;
  final String label;

  static CompanionExtensionType? fromWire(String? value) {
    if (value == null) return null;
    for (final type in CompanionExtensionType.values) {
      if (type.wireName == value.trim().toLowerCase()) return type;
    }
    return null;
  }
}

enum CompanionRemoteKey {
  up('up'),
  down('down'),
  left('left'),
  right('right'),
  ok('ok'),
  back('back'),
  home('home'),
  search('search'),
  playPause('play_pause'),
  seekBack('seek_back'),
  seekForward('seek_forward'),
  mute('mute'),
  subtitles('subtitles'),
  audioTrack('audio_track'),
  info('info');

  const CompanionRemoteKey(this.wireName);

  final String wireName;

  static CompanionRemoteKey? fromWire(String? value) {
    if (value == null) return null;
    for (final key in CompanionRemoteKey.values) {
      if (key.wireName == value.trim().toLowerCase()) return key;
    }
    return null;
  }
}

sealed class CompanionEvent {
  const CompanionEvent(this.timestamp);

  final DateTime timestamp;
}

class CompanionAddExtensionEvent extends CompanionEvent {
  const CompanionAddExtensionEvent({
    required this.type,
    required this.urlOrShortcode,
    required DateTime timestamp,
  }) : super(timestamp);

  final CompanionExtensionType type;
  final String urlOrShortcode;

  @override
  String toString() => 'Add ${type.wireName}: $urlOrShortcode';
}

class CompanionRemoteKeyEvent extends CompanionEvent {
  const CompanionRemoteKeyEvent({
    required this.key,
    required DateTime timestamp,
  }) : super(timestamp);

  final CompanionRemoteKey key;

  @override
  String toString() => 'Key: ${key.wireName}';
}

class CompanionTextInputEvent extends CompanionEvent {
  const CompanionTextInputEvent({
    required this.text,
    required this.submit,
    required DateTime timestamp,
  }) : super(timestamp);

  final String text;
  final bool submit;

  @override
  String toString() => 'Text(${submit ? "submit" : "type"}): ${text.length} chars';
}

class CompanionFileUploadEvent extends CompanionEvent {
  const CompanionFileUploadEvent({
    required this.filename,
    required this.savedPath,
    required this.kind,
    required this.sizeBytes,
    required DateTime timestamp,
  }) : super(timestamp);

  final String filename;
  final String savedPath;

  /// Either `cs3` or `backup`.
  final String kind;
  final int sizeBytes;

  @override
  String toString() => 'Upload ($kind): $filename ($sizeBytes bytes)';
}

class CompanionClearanceEvent extends CompanionEvent {
  const CompanionClearanceEvent({
    required this.url,
    required this.cookies,
    this.userAgent,
    required DateTime timestamp,
  }) : super(timestamp);

  final String url;
  final Map<String, String> cookies;
  final String? userAgent;

  @override
  String toString() => 'Clearance: $url (${cookies.length} cookies)';
}

class CompanionStatus {
  const CompanionStatus({
    required this.isRunning,
    this.host,
    this.port,
    this.pin,
    this.connectedClients = 0,
    this.deviceName = 'LG UA82 webOS TV',
    this.recentLogs = const [],
  });

  final bool isRunning;
  final String? host;
  final int? port;
  final String? pin;
  final int connectedClients;
  final String deviceName;
  final List<String> recentLogs;

  /// Full URL encoded inside the TV QR code (includes pairing PIN for 1-tap connect).
  String? get pairingUrl {
    if (!isRunning || host == null || port == null || pin == null) return null;
    return 'http://$host:$port/?pin=$pin';
  }

  String? get baseUrl {
    if (!isRunning || host == null || port == null) return null;
    return 'http://$host:$port';
  }
}
