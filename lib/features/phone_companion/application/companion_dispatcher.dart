/// Maps Phone Companion events to Flutter keyboard/focus events and extension callbacks.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../domain/companion_models.dart';

typedef ExtensionInstallHandler = Future<void> Function(
  CompanionExtensionType type,
  String urlOrShortcode,
);
typedef FileUploadHandler = Future<void> Function(CompanionFileUploadEvent upload);
typedef ClearanceHandler = Future<void> Function(CompanionClearanceEvent clearance);
typedef PlayerShortcutHandler = void Function(CompanionRemoteKey key);

class CompanionDispatcher {
  CompanionDispatcher({
    this.onInstallExtension,
    this.onFileUpload,
    this.onClearance,
    this.onPlayerShortcut,
    this.onSearchText,
    this.onNavigateHome,
    this.onOpenSearch,
    this.onBack,
  });

  final ExtensionInstallHandler? onInstallExtension;
  final FileUploadHandler? onFileUpload;
  final ClearanceHandler? onClearance;
  final PlayerShortcutHandler? onPlayerShortcut;
  final void Function(String text, bool submit)? onSearchText;
  final VoidCallback? onNavigateHome;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onBack;

  /// Maps a remote navigation key to its Flutter [LogicalKeyboardKey].
  static LogicalKeyboardKey? logicalKeyFor(CompanionRemoteKey key) => switch (key) {
        CompanionRemoteKey.up => LogicalKeyboardKey.arrowUp,
        CompanionRemoteKey.down => LogicalKeyboardKey.arrowDown,
        CompanionRemoteKey.left => LogicalKeyboardKey.arrowLeft,
        CompanionRemoteKey.right => LogicalKeyboardKey.arrowRight,
        CompanionRemoteKey.ok => LogicalKeyboardKey.select,
        CompanionRemoteKey.back => LogicalKeyboardKey.escape,
        CompanionRemoteKey.playPause => LogicalKeyboardKey.mediaPlayPause,
        CompanionRemoteKey.seekBack => LogicalKeyboardKey.mediaRewind,
        CompanionRemoteKey.seekForward => LogicalKeyboardKey.mediaFastForward,
        CompanionRemoteKey.mute => LogicalKeyboardKey.audioVolumeMute,
        _ => null,
      };

  Future<void> dispatch(CompanionEvent event) async {
    switch (event) {
      case CompanionRemoteKeyEvent(:final key):
        _dispatchKey(key);
      case CompanionTextInputEvent(:final text, :final submit):
        _dispatchText(text, submit);
      case CompanionAddExtensionEvent(:final type, :final urlOrShortcode):
        await onInstallExtension?.call(type, urlOrShortcode);
      case CompanionFileUploadEvent():
        await onFileUpload?.call(event);
      case CompanionClearanceEvent():
        await onClearance?.call(event);
    }
  }

  void _dispatchKey(CompanionRemoteKey key) {
    switch (key) {
      case CompanionRemoteKey.up:
        FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.up);
      case CompanionRemoteKey.down:
        FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.down);
      case CompanionRemoteKey.left:
        FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.left);
      case CompanionRemoteKey.right:
        FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.right);
      case CompanionRemoteKey.ok:
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx != null) Actions.maybeInvoke(ctx, const ActivateIntent());
      case CompanionRemoteKey.back:
        onBack?.call();
      case CompanionRemoteKey.home:
        onNavigateHome?.call();
      case CompanionRemoteKey.search:
        onOpenSearch?.call();
      case CompanionRemoteKey.playPause:
      case CompanionRemoteKey.seekBack:
      case CompanionRemoteKey.seekForward:
      case CompanionRemoteKey.mute:
      case CompanionRemoteKey.subtitles:
      case CompanionRemoteKey.audioTrack:
      case CompanionRemoteKey.info:
        onPlayerShortcut?.call(key);
    }
  }

  void _dispatchText(String text, bool submit) {
    if (onSearchText != null) {
      onSearchText!(text, submit);
      return;
    }
    final state = FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>();
    if (state != null) {
      final value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      state.userUpdateTextEditingValue(value, SelectionChangedCause.keyboard);
    }
  }
}
