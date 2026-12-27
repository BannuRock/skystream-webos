/// Riverpod wiring connecting [PhoneCompanionServer] and [CompanionDispatcher]
/// to SkyStream's four extension ecosystems, manual site clearance, and router.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/addons/data/addon_repository.dart';
import '../../../core/cloudstream/cloudstream_repository.dart';
import '../../../core/logger/app_logger.dart';
import '../../../core/network/clearance/clearance.dart';
import '../../../core/network/clearance/clearance_store.dart';
import '../../../core/nuvio/data/nuvio_repository.dart';
import '../../../core/router/app_router.dart';
import '../../../core/webos/webos_platform.dart';
import '../../extensions/providers/extensions_controller.dart';
import '../data/phone_companion_server.dart';
import '../domain/companion_models.dart';
import 'companion_dispatcher.dart';

/// Broadcasts media shortcuts (`playPause`, `seekBack`, `seekForward`, `mute`,
/// `subtitles`, `audioTrack`) triggered from the Phone Helper web UI.
class PhoneCompanionShortcuts {
  final _controller = StreamController<CompanionRemoteKey>.broadcast();

  Stream<CompanionRemoteKey> get stream => _controller.stream;

  void emit(CompanionRemoteKey key) {
    if (!_controller.isClosed) _controller.add(key);
  }

  Future<void> dispose() => _controller.close();
}

final phoneCompanionShortcutsProvider = Provider<PhoneCompanionShortcuts>((ref) {
  final shortcuts = PhoneCompanionShortcuts();
  ref.onDispose(shortcuts.dispose);
  return shortcuts;
});

final phoneCompanionServerProvider = Provider<PhoneCompanionServer>((ref) {
  final uploadDir = isWebOs
      ? Directory(WebOsPaths.uploadDir)
      : Directory('${Directory.systemTemp.path}/skystream_companion_uploads');

  final server = PhoneCompanionServer(
    uploadDirectory: uploadDir,
    deviceName: isWebOs ? 'LG UA82 webOS TV' : 'SkyStream',
  );

  // Align upload directory with platform app support storage when off webOS.
  if (!isWebOs) {
    unawaited(
      getApplicationSupportDirectory().then((dir) {
        final target = Directory('${dir.path}/companion_uploads');
        unawaited(target.create(recursive: true));
      }).catchError((Object _) {}),
    );
  }

  final shortcuts = ref.read(phoneCompanionShortcutsProvider);
  final dispatcher = CompanionDispatcher(
    onInstallExtension: (type, urlOrShortcode) async {
      switch (type) {
        case CompanionExtensionType.cloudstreamRepo:
          await ref.read(cloudStreamRepositoryProvider.notifier).addRepository(urlOrShortcode);
        case CompanionExtensionType.skystreamRepo:
          await ref.read(extensionsControllerProvider.notifier).addRepository(urlOrShortcode);
        case CompanionExtensionType.nuvioRepo:
          await ref.read(nuvioRepositoryProvider.notifier).addRepository(urlOrShortcode);
        case CompanionExtensionType.stremioAddon:
          await ref.read(addonRepositoryProvider.notifier).install(urlOrShortcode);
      }
      talker.info('PhoneCompanion: Added ${type.wireName} ($urlOrShortcode)');
    },
    onFileUpload: (upload) async {
      talker.info('PhoneCompanion: Saved ${upload.kind} upload at ${upload.savedPath}');
    },
    onClearance: (clearance) async {
      final uri = Uri.tryParse(clearance.url);
      if (uri == null || uri.host.isEmpty) return;
      final site = Clearance.instance.siteKeys.siteOf(uri.host);
      final stored = [
        for (final entry in clearance.cookies.entries)
          StoredCookie(
            name: entry.key,
            value: entry.value,
            domain: uri.host,
            secure: uri.scheme == 'https',
          ),
      ];
      Clearance.instance.store.recordSolve(
        site,
        cookies: stored,
        agent: clearance.userAgent ?? 'SkyStream-PhoneHelper',
        url: clearance.url,
      );
      talker.info('PhoneCompanion: Saved ${stored.length} clearance cookie(s) for $site');
    },
    onPlayerShortcut: shortcuts.emit,
    onNavigateHome: () {
      try {
        ref.read(appRouterProvider).go('/home');
      } catch (_) {}
    },
    onOpenSearch: () {
      try {
        ref.read(appRouterProvider).go('/search');
      } catch (_) {}
    },
    onBack: () {
      try {
        final router = ref.read(appRouterProvider);
        if (router.canPop()) router.pop();
      } catch (_) {}
    },
  );

  final sub = server.events.listen((event) {
    unawaited(
      dispatcher.dispatch(event).catchError((Object e, StackTrace st) {
        talker.error('PhoneCompanion: Failed handling $event', e, st);
      }),
    );
  });

  ref.onDispose(() {
    unawaited(sub.cancel());
    unawaited(server.dispose());
  });

  return server;
});
