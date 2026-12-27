/// LG Magic Remote / webOS key-code mapper into semantic TV actions.
///
/// Key codes follow LG webOS TV Developer documentation (e.g., Back = 461,
/// Play = 415, Pause = 19, Stop = 413, FastForward = 417, Rewind = 412,
/// Red/Green/Yellow/Blue = 403..406, Info = 457).
library;

import '../../features/phone_companion/domain/companion_models.dart';

class WebOsRemoteKeys {
  const WebOsRemoteKeys._();

  static const int back = 461;
  static const int ok = 13;
  static const int left = 37;
  static const int up = 38;
  static const int right = 39;
  static const int down = 40;
  static const int play = 415;
  static const int pause = 19;
  static const int stop = 413;
  static const int fastForward = 417;
  static const int rewind = 412;
  static const int info = 457;
  static const int red = 403;
  static const int green = 404;
  static const int yellow = 405;
  static const int blue = 406;

  /// Converts an LG webOS remote key code to a shared [CompanionRemoteKey] action.
  static CompanionRemoteKey? toRemoteKey(int keyCode) => switch (keyCode) {
        up => CompanionRemoteKey.up,
        down => CompanionRemoteKey.down,
        left => CompanionRemoteKey.left,
        right => CompanionRemoteKey.right,
        ok => CompanionRemoteKey.ok,
        back => CompanionRemoteKey.back,
        play || pause => CompanionRemoteKey.playPause,
        rewind => CompanionRemoteKey.seekBack,
        fastForward => CompanionRemoteKey.seekForward,
        info => CompanionRemoteKey.info,
        red => CompanionRemoteKey.subtitles,
        green => CompanionRemoteKey.audioTrack,
        yellow => CompanionRemoteKey.search,
        blue => CompanionRemoteKey.home,
        _ => null,
      };
}
