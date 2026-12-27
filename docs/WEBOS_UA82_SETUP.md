# SkyStream TV for LG UA82 (webOS 26, Firmware `43.22.74`)

This guide covers building, deploying, and running the **Option B + Option C** port of SkyStream on your **LG UA82 (2025 UA8200, α7 AI Processor 4K Gen8, 2 GB RAM)** running **webOS 26 (`43.22.74`)**.

## Architecture

- **Primary UI & Lightweight Engine (Flutter for webOS):** Runs natively on webOS 26 via LG's official `lg-flutter-webos/flutter-webos` SDK (Flutter `3.47.9`, webOS NDK `11.4.0`). Stremio add-ons, SkyStream/Nuvio JS plugins (`quickjs-ng`), TMDB Explore, Trakt/Simkl/MAL/AniList sync, OpenSubtitles/SubDL/Subsource, and IntroDB/AniSkip run **without any JVM**.
- **On-Demand `.cs3` Runtime (`WebOsArtTransport`):** [`packages/cs3_engine/lib/webos_art_transport.dart`](../packages/cs3_engine/lib/webos_art_transport.dart) launches `sostk/cloudstream-webos-native`'s AArch64 `art_standalone` (`dalvikvm`) child process **only when a `.cs3` extension is used**, capped at `-Xmx192m` for the UA82's 2 GB shared RAM.
- **Native Playback Bridge (`WebOsVideoPlayerBridge`):** Handles `video_player_webos` requirements:
  - `transparent: true` in [`webos/appinfo.json`](../webos/appinfo.json)
  - Automatic loopback proxy routing via `LocalProxyService` for streams with custom HTTP headers (`Referer`, `User-Agent`, `Origin`, `Cookie`)
  - 5-pipeline eviction tracking & safe `setVolume` guard
- **QR / Phone Helper (`lib/features/phone_companion/`):** Embedded local HTTP + WebSocket server on port `8765` (with ephemeral fallback) guarded by a 6-digit random pairing PIN. Scan the TV QR code with your phone on the same Wi-Fi to:
  - Add Stremio add-ons, CloudStream `.cs3` repos/shortcodes, SkyStream JS repos, or Nuvio repos
  - Upload `.cs3` plugins (ZIP magic-verified) or backup `.json` files (up to 25 MB)
  - Control the TV via D-pad, media buttons, and keyboard text/search push
  - Send manual site-clearance cookies (`cf_clearance`, `User-Agent`) when a source needs browser verification

## Build & Install Steps (on Ubuntu 22.04 / 24.04 / 26.04)

1. **Install LG's `flutter-webos` SDK & NDK:**
   ```bash
   ./scripts/setup-webos-sdk.sh
   ```
   Follow the printed steps to install Node 16 + `@webos-tools/cli` (`ares >= 3.2.4`), webOS NDK `11.4.0`, and run:
   ```bash
   flutter-webos doctor -v
   flutter-webos precache -f
   ```

2. **Enable Developer Mode on your LG UA82:**
   - Install **Developer Mode** from LG Content Store and sign in with your LG Developer account.
   - Toggle **Dev Mode Status** ON (TV reboots) and turn **Key Server** ON.
   - Register your TV on your PC:
     ```bash
     ares-setup-device
     flutter-webos devices
     ```

3. **Apply the webOS plugin overlay:**
   Merge the dependencies in [`webos/pubspec.webos.yaml`](../webos/pubspec.webos.yaml) into `pubspec.yaml`.
   > For older LG TVs (webOS 6–25), point those git URLs to `https://github.com/Webos-Flutter-Legacy-TV/plugins.git`.

4. **(Optional) Bundle AArch64 ART runtime for `.cs3` extensions:**
   Obtain or build `runtime-aarch64` from `sostk/cloudstream-webos-native` (`runtime/build.sh`, `runtime/make_dist.py`) and place it under `webos/runtime/runtime-aarch64/`.

5. **Build & Sideload `.ipk`:**
   ```bash
   flutter-webos build webos --release --dart-define=WEBOS=true
   ares-install -d <your_ua82_name> build/webos/org.skystream.webos_0.1.0_*.ipk
   ares-launch -d <your_ua82_name> org.skystream.webos
   ```

## Integration Status

- **Done:**
  - `PhoneCompanionDialog` + `phoneCompanionServerProvider` wired into `SettingsScreen` (`Phone Helper & Remote (QR)`).
  - `CompanionDispatcher` wired to `CloudStreamRepository`, `ExtensionsController`, `NuvioRepository`, `AddonRepository`, `Clearance.instance.store`, `appRouterProvider`, and `phoneCompanionShortcutsProvider`.
  - `PlayerRoute` routes to `WebOsVideoPlayerScreen` when `isWebOs` is true (using `WebOsVideoPlayerBridge` + `LocalProxyService` header relay).
  - `WebOsArtTransport` wired into `Cs3Engine.start()` when `Platform.operatingSystem == 'webos'`.
  - `packages/flutter_js_ng/webos/CMakeLists.txt` added and `flutter_js.dart` / `quickjs/ffi.dart` updated for `QuickJsRuntime2` + `libflutter_js_plugin.so` on webOS.
- **Remaining on real LG hardware / NDK:**
  1. Override `webOsMediaBackendFactoryProvider` in the `flutter-webos` entrypoint with a `VideoPlayerController.networkUrl`-backed `WebOsMediaBackend`.
  2. Cross-compile `packages/flutter_js_ng/webos/CMakeLists.txt` with webOS NDK `11.4.0` and bundle `libflutter_js_plugin.so`.
  3. Optionally bundle `runtime-aarch64` from `sostk/cloudstream-webos-native` for `.cs3` extensions.
  4. Replace `challenge_browser` calls on webOS with `WebOsChallengeFallback` pointing to the active `PhoneCompanionServer`.
