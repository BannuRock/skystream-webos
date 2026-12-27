/// LG Magic Remote / webOS key-code mapper into semantic TV actions.
///
/// Key codes follow LG webOS TV Developer documentation (e.g., Back = 461,
/// Play = 415, Pause = 19, Stop = 413, FastForward = 417, Rewind = 412,
/// Red/Green/Yellow/Blue = 403..406, Info = 457).
///
/// On `flutter-webos`, remote buttons may arrive either as standard Flutter
/// [LogicalKeyboardKey] constants (e.g. `goBack`, `mediaPlayPause`, `arrowLeft`)
/// or as raw LG key codes in `logicalKey.keyId`. [fromLogicalKey] handles both.
library;

import 'package:flutter/services.dart';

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

  /// Converts an LG webOS raw remote key code to a shared [CompanionRemoteKey].
  static CompanionRemoteKey? toRemoteKey(int keyCode) => switch (keyCode) {
        up => CompanionRemoteKey.up,
        down => CompanionRemoteKey.down,
        left => CompanionRemoteKey.left,
        right => CompanionRemoteKey.right,
        ok => CompanionRemoteKey.ok,
        back || stop => CompanionRemoteKey.back,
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

  /// Maps a Flutter [LogicalKeyboardKey] from `flutter-webos` into a semantic
  /// [CompanionRemoteKey], handling both Flutter key constants and raw webOS codes.
  static CompanionRemoteKey? fromLogicalKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.exit ||
        key == LogicalKeyboardKey.mediaStop) {
      return CompanionRemoteKey.back;
    }
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      return CompanionRemoteKey.playPause;
    }
    if (key == LogicalKeyboardKey.mediaRewind ||
        key == LogicalKeyboardKey.mediaSkipBackward ||
        key == LogicalKeyboardKey.mediaStepBackward) {
      return CompanionRemoteKey.seekBack;
    }
    if (key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.mediaSkipForward ||
        key == LogicalKeyboardKey.mediaStepForward) {
      return CompanionRemoteKey.seekForward;
    }
    if (key == LogicalKeyboardKey.audioVolumeMute) {
      return CompanionRemoteKey.mute;
    }
    if (key == LogicalKeyboardKey.info) {
      return CompanionRemoteKey.info;
    }
    if (key == LogicalKeyboardKey.colorF0Red) {
      return CompanionRemoteKey.subtitles;
    }
    if (key == LogicalKeyboardKey.colorF1Green) {
      return CompanionRemoteKey.audioTrack;
    }
    if (key == LogicalKeyboardKey.colorF2Yellow) {
      return CompanionRemoteKey.search;
    }
    if (key == LogicalKeyboardKey.colorF3Blue ||
        key == LogicalKeyboardKey.home ||
        key == LogicalKeyboardKey.browserHome) {
      return CompanionRemoteKey.home;
    }
    if (key == LogicalKeyboardKey.arrowUp) return CompanionRemoteKey.up;
    if (key == LogicalKeyboardKey.arrowDown) return CompanionRemoteKey.down;
    if (key == LogicalKeyboardKey.arrowLeft) return CompanionRemoteKey.left;
    if (key == LogicalKeyboardKey.arrowRight) return CompanionRemoteKey.right;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      return CompanionRemoteKey.ok;
    }

    return toRemoteKey(key.keyId);
  }

  /// True when [key] represents Back / Exit on an LG remote or keyboard.
  static bool isBackKey(LogicalKeyboardKey key) =>
      fromLogicalKey(key) == CompanionRemoteKey.back;
}
