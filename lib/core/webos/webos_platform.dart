/// LG webOS platform detection and hardware profile tuned for LG UA82 (webOS 26, fw 43.22.74).
library;

import 'dart:io';

import '../providers/device_info_provider.dart';

/// True when running inside LG's `flutter-webos` embedder (or when forced via `--dart-define=WEBOS=true`).
bool get isWebOs {
  const forced = bool.fromEnvironment('WEBOS', defaultValue: false);
  if (forced) return true;
  if (Platform.operatingSystem.toLowerCase() == 'webos') return true;
  return Platform.environment.containsKey('WEBOS_APP_ID');
}

/// Hardware profile defaults for LG UA82 (2025 UA8200, α7 AI Processor 4K Gen8, 2 GB RAM, webOS 26).
const DeviceProfile webOsUa82Profile = DeviceProfile(
  isTv: true,
  isTablet: false,
  isDesktopOS: false,
  physicalRamMb: 2048,
  // Mark standard/conservative so video buffers & image caches stay healthy on 2 GB shared RAM.
  tier: DeviceTier.standard,
  obeysOrientationRequests: false,
);

/// Default paths inside LG webOS Developer Mode / app sandbox.
class WebOsPaths {
  const WebOsPaths._();

  static const String appId = 'org.skystream.webos';
  static const String tmpRoot = '/tmp/$appId';
  static const String artRuntimeDir = 'runtime/runtime-aarch64';
  static const String artDataDir = '$tmpRoot/rt';
  static const String uploadDir = '$tmpRoot/uploads';
}
