# SkyStream webOS — Windows Laptop Migration & Local Development Guide

This guide documents migrating **SkyStream for LG webOS 26 (`org.skystream.webos`)** from the remote Antigravity cloud VM to your **Windows laptop (`D:` drive)** while keeping all physical TV deployment, debugging, and logs local.

## 1. Source of Truth & Version Provenance

- **GitHub repository:** `https://github.com/BannuRock/skystream-webos`
- **Active app version on TV:** `v0.1.6` — commit **`90f9fc37541e04dd9f2362ce798c2e7ac340d400`** (`origin/main`)
- **CI artifact for `v0.1.6`:** GitHub Actions workflow **`Build LG webOS 26 IPK`**, run `52331615172`, artifact `skystream-webos26-ipk` (`107,231,840` bytes, `Installed-Size: 264,004,418` bytes, IPK SHA-256 `e85305b89b662f30ec17f6ebb57f878facafe7aa71e72786722f0c84c377dc7a`)
  - Verified on-TV `skystream` SHA-256: `b6378a8bdbf17df91addd0f6bc2f6d49c2947464b4de0b96aaa0821d03c477ac` (exact match)
  - Verified on-TV `lib/libapp.so` SHA-256: `52ea3b7e4c12ca39c09ac930ae960681300d22d85766c5a4f48be6a03e9da373` (exact match)
- **Migration handoff branch:** `chore/windows-migration-handoff` (branched directly from `90f9fc37`; adds these scripts, `.gitignore` entry for `webos/flutter/`, and this doc without altering `v0.1.6` app code).
- **Submodules / Git LFS:** **None** (`.gitmodules` and `.gitattributes` are not used).

## 2. Target Physical TV Specifications (`ua82`)

| Property | Verified Value |
|---|---|
| Model | `43UA82006LA.DTRFLJL` (`K25LP_DVB_AJ`) |
| Firmware / SDK | `43.22.74` / webOS SDK `11.2.0` |
| Kernel / Userspace | Linux `6.12.44` `aarch64` kernel, **32-bit ARM userspace** |
| RAM | `1,707 MiB` total usable (`~265–310 MiB` free during `v0.1.6` testing), `899 MiB` swap |
| Developer storage | `/dev/mmcblk0p60` (`ext4`, `rw`): `979.2 MiB` total, `305.1 MiB` available *with `v0.1.6` installed* |
| Installed `v0.1.6` footprint | `runtime/` `191.1 MiB`, `appdata/` `57.5 MiB`, `lib/` `37.7 MiB`, `bin/` `11.6 MiB` (`TorrServer-linux-arm`), `data/` `11.5 MiB` |
| SSH access | `prisoner@192.168.1.5:9922` (via local `ares-novacom.cmd -d ua82` — never commit or upload SSH keys/passphrases) |

> **Jailer mount namespace note:** `org.skystream.webos` executes as UID `5680` under LG's `jailer` (`jail_app.conf`). Paths inside `/tmp/org.csweb.tv/rt` (symlink) and `/tmp/org.skystream.webos/art/runtime.log` are invisible from the `prisoner` SSH shell even while `dalvikvm` is running. Persistent files under `appdata/` **are** visible from SSH.

## 3. Windows vs. WSL2 Build Feasibility

| Option | Can build native webOS ARM IPK? | Notes |
|---|---|---|
| **A. Native Windows (`flutter` on `D:`)** | **No** | LG officially states `flutter-webos` and webOS NDK `11.4.0` are **Linux (Ubuntu) x86_64 only**. Ordinary Windows Flutter / Android SDK cannot compile webOS ARM targets. |
| **B. WSL2 Ubuntu (VHDX on `D:\WSL\`) + Windows deployment** | **Yes (recommended local build)** | Full local cross-compilation, packaging, and tests. **Important:** LG's shader compiler (`impellerc`) requires POSIX `chmod`, so the **WSL2 build checkout must live on WSL2 `ext4`** (e.g. `~/projects/skystream-webos`), **not** `/mnt/d/...` (NTFS). Store the WSL2 VHDX itself on `D:\WSL\Ubuntu` so large SDKs/caches stay off `C:`. |
| **C. Docker DevContainer (`lg-flutter-webos/devcontainer`)** | **Yes** | Alternative to bare WSL2; still requires Docker + WSL2 Linux filesystem for the project clone. |
| **D. Windows editing + GitHub Actions CI + local `ares-install.cmd`** | **Yes (recommended zero-setup fallback)** | Already proven working for `v0.1.4`–`v0.1.6`. Edit in `D:\Rock\Project\skystream-webos`, push, dispatch `Build LG webOS 26 IPK`, download `.ipk` to `D:\Dev\webOS\IPK\`, and deploy via `scripts/windows/Deploy-IPK.ps1`. |

## 4. Recommended `D:` Drive Layout

```text
D:\
├── Rock\
│   └── Project\
│       └── skystream-webos\          # Windows Git working copy (editing, docs, PS scripts, git push)
├── Dev\
│   ├── Packages\
│   │   └── npm-global\               # Existing @webos-tools/cli 3.2.6 (do not reinstall)
│   └── webOS\
│       ├── IPK\                      # Versioned .ipk artifacts + v0.1.6 rollback copy
│       └── Logs\                     # PowerShell transcripts & TV diagnostic reports
└── WSL\
    └── Ubuntu\                       # WSL2 Ubuntu ext4.vhdx (holds ~/webos-sdk, ~/projects/skystream-webos, caches)
```

Keep existing working Windows tools untouched (`Git 2.56.1`, `Node 24.24.0`, `npm 11.21.3`, `Python 3.12 / uv`, `JDK 21`, `Android SDK`, `Flutter`, `@webos-tools/cli 3.2.6`).

## 5. Binary & External Dependency Inventory

| Dependency | Version / Source | Size | Tracked in Git? | Verified SHA-256 / Restoration |
|---|---|---|---|---|
| `flutter-webos` SDK | `lg-flutter-webos/flutter-webos` (Flutter `3.47.9`, Dart `3.13.7`) | ~1.5–2 GiB w/ artifacts | No (external SDK) | Cloned by `scripts/restore-webos-deps.sh`; run `flutter-webos precache -f` |
| webOS NDK | `lg-flutter-webos/ndk` tag `11.4.0` (`webos-ndk-flutter-starfish-x86_64-ca9v1-11.4.0.sh`) | `355 MB` installer (~1.5 GiB extracted) | No | `d64cf51ddea6f2e1ef1d56b163d7bfc03850b2516600555a90e05e1352176ca2` |
| `sostk` ART runtime (`ld-musl-aarch64.so.1`, `low4g.so`, `dalvikvm`, `libnativehelper.so`, `libstdc++.so.6`, `boot/arm64/*`, `csweb/cloudstream.jar`, `csweb-host.dex`, `ICU 78.1`, `trust/cacerts`) | `sostk/cloudstream-webos-native` tag `v1.1.1` (`runtime-aarch64-c5772ecbf0197ada.tar.gz`) | `77 MB` archive (`191.1 MiB` extracted) | No | `c5772ecbf0197adab2fbd751f583bc8ebb58a5e25a11f1713a12583307ad19d2` |
| webOS Flutter plugins (`video_player_webos`, `path_provider_webos`, `shared_preferences_webos`, `connectivity_plus_webos`, `url_launcher_webos`, `webos_service_bridge`) | `lg-flutter-webos/plugins` (`ref: main`, resolved commit `1ed3e5`) | Fetched by `pub get` | Overlay in `webos/pubspec.webos.yaml` | Applied via `scripts/apply-webos-overlay.sh` |
| QuickJS-NG (`libflutter_js_plugin.so`) | Source in `packages/flutter_js_ng/cxx/` | `645 KiB` stripped ARM | Source tracked; `.so` built | Built by `cmake -S packages/flutter_js_ng/webos -B build/quickjs-webos` |
| `TorrServer-linux-arm` | Source in `packages/flutter_torrent_server/go_src/` (`go.mod` `go 1.26.0`, toolchain `go1.26.8`) | `11.6 MiB` stripped ARM | Source tracked; binary built | Built with `CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -ldflags="-s -w"` |
| `*.g.dart` generated files | `riverpod_generator`, `go_router_builder`, etc. | Regenerated | Ignored (except `messages.g.dart`) | `flutter-webos gen-l10n && dart run build_runner build` |
| Desktop binaries (`TorrServer-*`, `OpenJDKRuntime.xcframework`, `cs3_engine/assets/{engine,runtime}`) | Tracked upstream for desktop/iOS | >130 MiB | Yes (trimmed from webOS IPK) | Removed inside `scripts/build-webos-local.sh` before `ares-package` |

## 6. Windows PowerShell 5.1 Setup & Clone

Run in **Windows PowerShell 5.1**:

```powershell
# 1. Ensure required D: directories exist
New-Item -ItemType Directory -Force -Path "D:\Rock\Project", "D:\Dev\webOS\IPK", "D:\Dev\webOS\Logs" | Out-Null

# 2. Clone safely (never overwrites an existing folder)
$dest = "D:\Rock\Project\skystream-webos"
if (Test-Path $dest) {
    Write-Warning "Destination already exists: $dest — skipping clone."
} else {
    git clone https://github.com/BannuRock/skystream-webos.git $dest
}

# 3. Verify origin, branch, commit SHA, and status
git -C $dest remote -v
git -C $dest branch -vv
git -C $dest log -3 --oneline
git -C $dest status --short

# 4. Run read-only environment & TV checks
#    (If checking out the handoff branch before merging to main:)
#    git -C $dest fetch origin
#    git -C $dest checkout chore/windows-migration-handoff
& "$dest\scripts\windows\Verify-Env.ps1"
& "$dest\scripts\windows\Check-TV.ps1"
```

*(Note: Keep your Windows `PUB_CACHE` / `GRADLE_USER_HOME` / `UV_CACHE_DIR` on `D:` if desired, without modifying system security or existing tool installs.)*

## 7. Local Build Workflow (WSL2 Ubuntu on `D:\WSL\Ubuntu`)

Inside WSL2 Ubuntu (after verifying virtualization and placing the Ubuntu `.vhdx` on `D:\WSL\Ubuntu`):

```bash
# 1. System build deps (Ubuntu 24.04)
sudo apt-get update
sudo apt-get install -y curl unzip cmake pkg-config file libgtk-3-0 libgtk-3-dev git ninja-build clang python3

# 2. Clone into WSL2 ext4 (required for impellerc POSIX permissions)
mkdir -p ~/projects
git clone https://github.com/BannuRock/skystream-webos.git ~/projects/skystream-webos
cd ~/projects/skystream-webos
# Optional: git checkout chore/windows-migration-handoff

# 3. Restore & SHA-256-verify NDK 11.4.0 + flutter-webos + sostk ART runtime
#    Review LG's SDK license before passing INSTALL_NDK=1.
INSTALL_NDK=1 BUNDLE_ART=1 ./scripts/restore-webos-deps.sh

# 4. Install Node 20 + @webos-tools/cli (inside WSL2 for ares-package)
#    and Go 1.26.x (if BUNDLE_TORRSERVER=1).

# 5. Build, verify permissions & hashes, and copy IPK to D:\Dev\webOS\IPK
COPY_TO_WINDOWS_DIR=/mnt/d/Dev/webOS/IPK ./scripts/build-webos-local.sh
```

> **Note:** Local WSL2 builds have **not** yet been executed on your Windows laptop. Verify the generated IPK hash and metadata before deploying.

## 8. Physical TV Deployment, Control & Diagnostics (Windows PowerShell 5.1)

All scripts under `scripts/windows\` are read-only except explicit install/launch/close operations:

```powershell
$scripts = "D:\Rock\Project\skystream-webos\scripts\windows"

# Read-only health check & diagnostic collection
& "$scripts\Check-TV.ps1"
& "$scripts\Collect-Diagnostics.ps1"

# Safe install (prints SHA-256, current TV version, free space; requires typing YES)
& "$scripts\Deploy-IPK.ps1" -IpkPath "D:\Dev\webOS\IPK\org.skystream.webos_0.1.7_arm.ipk"

# Launch / close / status
& "$scripts\Control-TV.ps1" -Action status
& "$scripts\Control-TV.ps1" -Action launch
& "$scripts\Control-TV.ps1" -Action close
```

## 9. Rollback Procedure

1. Keep a copy of **`org.skystream.webos_0.1.6_arm.ipk`** (from GitHub Actions run `52331615172`, artifact `skystream-webos26-ipk`, SHA-256 `e85305b89b662f30ec17f6ebb57f878facafe7aa71e72786722f0c84c377dc7a`) in `D:\Dev\webOS\IPK\`.
2. Run:
   ```powershell
   & "D:\Rock\Project\skystream-webos\scripts\windows\Rollback-IPK.ps1" -LaunchAfterInstall
   ```
3. Reinstalling over the same `org.skystream.webos` ID preserves `appdata/`.

## 10. Current Limitations (Cannot Yet Be Reproduced Locally Without Setup)

- **Physical TV testing & SSH** cannot run from the remote cloud VM (LAN-local only).
- **Direct Windows native build** is unsupported by LG; requires WSL2 Ubuntu (or Docker DevContainer, or GitHub Actions CI).
- **Unpinned upstream refs:** `build-webos-ipk.yml` currently clones `lg-flutter-webos/flutter-webos` at `HEAD` and `lg-flutter-webos/plugins` at `ref: main` (recommend pinning exact SHAs in a follow-up PR once verified).
- **Persistent on-TV bootstrap logs** (`appdata/.../logs/skystream_diagnostics.log`) are planned for Phase 1 (`v0.1.7`) — `v0.1.6` still writes ART `runtime.log` into jailed `/tmp`.
- **`skystream` ~48% continuous idle CPU** on `v0.1.6` (`PID 14001`) remains uninvestigated and should be profiled in Phase 2/3.
