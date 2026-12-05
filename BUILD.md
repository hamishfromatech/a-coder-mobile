# A-Coder Mobile — Build Status

_Last updated: 2026-11-17_

## Product

A Flutter client (iOS + Android) that pairs once with a desktop running
`a-coder-cli serve`, then watches and drives the coding agent from anywhere on
the LAN: live streaming transcript, approvals, steering, queued follow-ups,
sessions, models, and settings.

```
Flutter app ──WS(/rpc, Bearer)── a-coder-cli serve ──stdio NDJSON── engine (--mode rpc)
```

- Protocol contract: [`app/lib/core/protocol/`](app/lib/core/protocol)
- Bridge: `a-coder-cli serve` in
  `../a-coder-cli/packages/coding-agent/src/serve/`
- App architecture: [`app/lib/`](app/lib)
- Screens: [`app/lib/features/`](app/lib/features)
- Test strategy + honest gap list: [`QA.md`](QA.md)

## Where things live

| Path | What |
|---|---|
| `app/` | Flutter client (all code + tests) |
| `QA.md` | Test commands, device matrix, known coverage gaps |
| `.github/workflows/mobile.yml` | CI: analyze + tests + coverage |
| `bridge/` | **Retired.** Canonical bridge lives in the CLI repo (see `bridge/README.md`) |

The bridge is now `a-coder-cli serve`:
`../a-coder-cli/packages/coding-agent/src/serve/` with tests in
`../a-coder-cli/packages/coding-agent/test/serve/`.

The build plan and specs (`plan/`) are kept on the development machine only and
are git-ignored; they are not part of this repository.

## Shipped

**M0/M1 — Bridge (in the CLI repo)**

- Authenticated WS at `/rpc`, `/health`, `/info`; timing-safe token check;
  10/15-min per-IP rate limit; mDNS announce (`_a-coder._tcp`); QR + manual code.
- Engine pump spawns `--mode rpc`, NDJSON fan-out, single-writer queue,
  crash restart (max 2), idle exit, graceful SIGTERM/SIGINT shutdown.
- Hardened for mobile: bounded per-client send queues with `slow_client`
  eviction, engine stdout never blocks on a slow socket, keepalive ping,
  shutdown drain (~2 s), 16 MiB line cap.
- 42 vitest tests pass (+4 env-gated real-engine conformance tests).

**M6 — Extensions (shipped behind flags) ✅**

- **Scheduled tasks** (`/cron`, `FeatureFlags.enableCron`): list, enable/disable,
  run now, delete, job detail (prompt, cwd, variables, last error) and run
  history. Fed by `cron_list`/`cron_runs` + `cron_update` pushes.
- **Your Office** (`/office`, `FeatureFlags.enableOffice`): roster with live
  statuses, huddles with previews, errands, pending supervisor prompts, and a
  huddle room (messages, working indicators, send/stop).
- **`wss://` + certificate pinning**: `a-coder-cli serve --tls-cert/--tls-key`
  serves TLS; the QR carries `tls:true` + the SHA-256 `pin`; the app pins
  self-signed LAN certs and shows a TLS/pinned badge per machine. The **Manual**
  tab carries the same two values — a *Use TLS (wss://)* switch (off by default)
  and an optional validated certificate-pin field — so a TLS-only bridge is
  reachable without a camera (THE-191). mDNS TXT advertises `tls=1`.
- **Push relay**: deferred post-v1 (board scope decision, 2026-11-17); v1 is
  LAN-only. The implementable design is kept current in
  `plan/11-push-relay-spike.md`; no relay client, APNs/FCM dependency, or
  notification permission prompt ships.

**M2/M3/M4 — Client core**

- Protocol: typed messages/commands/events/responses; LF-only wire codec with
  U+2028 safety, bounded accumulation, multi-MB lines.
- Connection: state machine, exponential backoff (1→2→4→8→15 s ±20 %),
  single in-flight connect, resume/network-change coalescing, ordered resync
  (`get_state` → `get_messages` → `get_sessions_status`), stale-response
  discard, terminal 401 handling, no completer/timer leaks.
- Hosts: secure token storage (Keychain/Keystore), atomic metadata writes,
  corrupt-state healing, active-host fallback.
- Chat: streaming transcript (16 fps coalescing), thinking blocks, markdown +
  syntax highlight with bounded LRU cache, inline tool cards (bash/read/write/
  edit diffs) with status + elapsed + bounded output, approvals with countdown
  and always-allow rules, question/select/input/editor/notify cards, queue with
  restore/remove, scroll anchoring with jump-to-latest, skeleton loading.
- Sessions: typed rows, search (debounced), rename with undo, delete/stop
  confirmation, child-session badge, background sheet with abort.
- Pairing: QR scan + manual entry + LAN discovery states, validation, recovery.
- Settings: machines (test/remove/active), appearance (theme, chat text size),
  about, forget-device guard.
- Platform: iOS ATS/Bonjour/camera/photo-library keys; Android cleartext +
  network state; backups disabled for pairing secrets; release icons/splash.
- Accessibility: semantics on primary controls, reduced-motion handling,
  200 % text-scale checks, no overflow at 320 dp.
- Transcript paging via `get_transcript_page` (80-entry pages, scroll-up load),
  inline image history with a full-screen viewer, and file-history rewind.

**On-device LFM3 — `feat/on-device-lfm3` (2026-11-04, pending push)**

- **Modes**: text (`LFM3-1.7B`), voice (`LFM3-Audio-2B` + `mmproj`) and
  multimodal Omni (`LFM3-Omni-2B` + `mmproj`). Q4_K_M GGUF, LFM Open License
  v1.0; models are not bundled in the APK.
- **Entry points**: the On-device hub opens from the pairing screen, the home
  memory icon and Settings. It lists each mode with installed state, download
  progress, import (main GGUF then `mmproj`) and delete-to-free-storage.
- **Chat**: streaming text with a collapsible Thinking block, Markdown with
  horizontally scrolling code blocks and copy, image attachments with a caption
  preview, push-to-talk at 16 kHz mono with Cancel/Send in the recording bar.
- **Speech**: LFM3 native speech output through the pinned `llamadart` fork
  (`lfm3-tts`, `ae5684b`); no system TTS and no cloud calls. Auto-speak can be
  muted, answers can be replayed, and the reply language is selectable (English
  default, 18 LFM3 languages).
- **Persistence**: transcripts survive restarts and are re-fed as text when the
  model loads again, so context continues across sessions. Voice turns are
  stored as `🎤 Voice message`, image turns as the caption or `🖼 Image`.
- **Runtime**: one llama.cpp engine per mode, app-lifetime so the screen does
  not reload a 1 GB model; unloaded when switching modes. Streaming UI updates
  are throttled to ~30 fps and Markdown is parsed once a reply completes.
- **Platform**: arm64 Android release build (native runtime); `RECORD_AUDIO`
  and `NSMicrophoneUsageDescription` declared.
- Contract and known limits: [`docs/on-device.md`](docs/on-device.md).

## Desktop visual parity

The mobile UI now follows `desktop-app/DESIGN.md` rather than merely sharing
its color tokens:

- **Type scale**: 13 px conversation body, 11 px captions, 15 px titles, 10 px
  mono micro-labels; dense 13/11 list rows.
- **Chat**: translucent `pi-glass` user bubble (12 px radius, 88 % width,
  hairline), flat assistant rows with the 28 px accent avatar, bordered
  thinking block, hairline tool cards, a 16 px glass composer, and a static
  radial backdrop wash (no per-frame blend).
- **Chrome**: flat list tiles, uppercase panel labels, 8 px mono status chips,
  overlay shadow tokens (`PiRadius`, `PiType`, `GlassSurface`, `AssistantAvatar`
  in `lib/design/primitives.dart`).
- **Goldens** now load Roboto, JetBrains Mono and Material Icons from the SDK /
  bundled assets, so they verify real glyphs instead of Ahem boxes.

## Toolchain

Recorded 2026-11-03 on the build machine (macOS 26.5.1, build 25F80,
darwin-arm64). The host has since been upgraded to **macOS 27.2
(26B123)**; the Flutter/Dart versions below are unchanged, and golden text
antialiasing now differs slightly from the `macos-26`-owned baselines. That
drift is measured and tolerated within fixed bounds by the golden comparator —
see *Golden baselines vs host OS* in [`QA.md`](QA.md#golden-baselines-vs-host-os-policy-settled-2026-11-17).

| Tool | Version | Location |
|---|---|---|
| Flutter | 3.47.5, channel `stable`, framework `6a19cca564` (2026-09-17) | `/Users/hamishfromatech/develop/flutter` |
| Dart | 3.13.4 | bundled with Flutter |
| DevTools | 2.60.0 | bundled with Flutter |
| CocoaPods | 1.16.2 | system |
| Android SDK | 36.0.0 (platforms android-35 + android-36, build-tools 36.0.0) | `/opt/homebrew/share/android-commandlinetools` |
| Android emulator | 37.2.13.0 (build 16740729) | `/opt/homebrew/share/android-commandlinetools/emulator` |
| Android AVD | `acoder_pixel_api35` — Pixel 7, Android 15 (API 35), arm64-v8a | `~/.android/avd/` |
| JDK | OpenJDK 17.0.20.1 (Homebrew) | via `JAVA_HOME` |
| Xcode | **absent** — only Command Line Tools 16.4.0.0.1 (re-checked 2026-11-17) | `/Library/Developer/CommandLineTools` |

`flutter`/`dart` are on `PATH` persistently via `~/.zprofile`
(`export PATH="$HOME/develop/flutter/bin:$PATH"`). Flutter 3.47.5 clears the
`flutter: '>=3.24.0'` constraint in `app/pubspec.yaml`.

`flutter doctor -v` (trimmed to the parts that carry information):

```
[✓] Flutter (Channel stable, 3.47.5, on macOS 26.5.1 25F80 darwin-arm64, locale en-US)
    • Flutter version 3.47.5 on channel stable at /Users/hamishfromatech/develop/flutter
    • Framework revision 6a19cca564 (7 weeks ago), 2026-09-17 14:13:22 -0400
    • Engine revision af7e796e16
    • Dart version 3.13.4
    • DevTools version 2.60.0

[✓] Android toolchain - develop for Android devices (Android SDK version 36.0.0)
    • Android SDK at /opt/homebrew/share/android-commandlinetools
    • Emulator version 37.2.13.0
    • Platform android-36, build-tools 36.0.0
    • Java version OpenJDK Runtime Environment Homebrew (build 17.0.20.1+0)
    • All Android licenses accepted.

[!] Xcode - develop for iOS and macOS
    ✗ Xcode installation is incomplete; a full installation is necessary for iOS and macOS development.
      Download at: https://developer.apple.com/xcode/
      Or install Xcode via the App Store.
      Once installed, run:
        sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
        sudo xcodebuild -runFirstLaunch
    • CocoaPods version 1.16.2

[✓] Chrome - develop for the web
    • Chrome at /Applications/Google Chrome.app/Contents/MacOS/Google Chrome

[✓] Connected device (2 available)
    • macOS (desktop) • macos  • darwin-arm64
    • Chrome (web)     • chrome • web-javascript

[✓] Network resources

! Doctor found issues in 2 categories.
```

### Xcode blocker (unresolved — needs a human)

Full Xcode is not installed, and installing it needs App Store /
developer.apple.com access plus `sudo`, so it cannot be done from an agent run.
Exact state of the gate:

```
$ xcodebuild -version
xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory '/Library/Developer/CommandLineTools' is a command line tools instance

$ xcode-select -p
/Library/Developer/CommandLineTools

$ xcrun simctl list runtimes
xcrun: error: unable to find utility "simctl", not a developer tool or in PATH
```

Human steps, in order:

1. Install Xcode (App Store, or the `.xip` from developer.apple.com).
2. `sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer`
3. `sudo xcodebuild -runFirstLaunch`
4. `sudo xcodebuild -license accept` if the license prompt appears.

Until step 1 happens there is no `xcodebuild -version`, no iOS simulator, no
`flutter run -d ios`, no `pod install` in `app/ios`, and the Xcode signing flow
in `README.md` cannot be exercised. Analyze, `flutter test` and the web build
are unaffected — the Dart toolchain does not need Xcode. (The Flutter app here
targets `android`, `ios` and `web` only; there is no `macos` desktop target in
`app/`, so nothing in this repo is built for the Mac.) CI builds the unsigned
IPA on a macOS runner instead (`.github/workflows/ios.yml`), so iOS artifact
production does not depend on this machine.

**Release gate (board, 2026-11-17):** v1 targets **2026-12-12**, RC
**2026-12-10**. Full Xcode is the only blocker for iOS device QA (THE-48) and
for producing a signed iOS archive. The board owns the install; step 1 is the
whole of the remaining work on this machine. Re-checked 2026-11-17: still
absent, `xcode-select -p` still `/Library/Developer/CommandLineTools`, and
`flutter doctor` now reports a single `!` (Xcode) because the Android licences
have since been accepted.

### iOS platform config (audited 2026-11-17 — needs no Xcode)

`app/ios/Runner/Info.plist` audited against the plugins the app actually ships,
because a missing usage string is a hard crash at first use and would otherwise
only surface during THE-48:

| Capability | Plugin | Declared |
|---|---|---|
| Camera / QR scan | `mobile_scanner` | `NSCameraUsageDescription` — present |
| Photo attach | `image_picker` | `NSPhotoLibraryUsageDescription` — present |
| Voice message | `record` | `NSMicrophoneUsageDescription` — **was missing, added 2026-11-17** |
| LAN bridge | `web_socket_channel` | `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_a-coder._tcp`), `NSAppTransportSecurity → NSAllowsLocalNetworking` — present |

On iOS, starting `record` without `NSMicrophoneUsageDescription` terminates the
app, so the voice button in `lib/features/local/local_chat_screen.dart` would
have failed device QA on its first tap. Android was already correct:
`RECORD_AUDIO` is declared in `android/app/src/main/AndroidManifest.xml`.

`app/ios/Podfile.lock` predates the `record` plugin (it lists `image_picker_ios`
and `mobile_scanner` only). That is expected and self-healing — the first
`flutter build ios` / `pod install` after Xcode is installed regenerates it.
Deployment target is `15.0` in both `Podfile` and `project.pbxproj`.

`plutil -lint app/ios/Runner/Info.plist` → `OK`.

`ITSAppUsesNonExemptEncryption` is not set, so App Store Connect will ask the
export-compliance question on every upload. Answering it once in the plist is a
known archive-time tidy-up, not a build blocker.

## Verification (current)

Measured on 2026-11-03 at `361f747`:

```bash
cd app
flutter pub get     # Got dependencies!
flutter analyze     # No issues found! (ran in 2.1s)
flutter test        # 267 passing, 0 failing, 0 skipped, ~8 s
```

`flutter test` prints two `MissingPluginException(No implementation found for
method stop on channel dev.steenbakker.mobile_scanner/scanner/method)` lines
while the pairing screens tear down. That is logged noise, not a failure —
every test still reports `success`.

Re-measured 2026-11-17 on `feat/on-device-lfm3` with the installed SDK
(`/Users/hamishfromatech/develop/flutter/bin/flutter`, Flutter 3.47.5), after
settling the host-OS golden policy (THE-111):

```bash
cd app
flutter pub get     # Got dependencies!
flutter analyze     # No issues found! (ran in 1.4s)
flutter test        # +289: All tests passed!
```

The full suite is green on macOS 27.2 (26B123) even though the baselines are
owned by `macos-26` CI. Nine goldens rasterise text antialiasing slightly
differently here: 0.053–0.084 % of pixels (142–242 px), max Δ42/255, every
differing pixel on a glyph edge, spread over ~100–150 disconnected specks.
That is environment noise, not a regression — `main` at `74a0bc1` in a clean
`git worktree` fails the same nine files with identical counts. The drift is
broader still: 39 more goldens drift by 0.007–0.049 %, which the old 0.05 %
threshold accepted silently.

Rather than refresh baselines off-host (which would move the mismatch into
CI), `app/test/flutter_test_config.dart` now accepts *bounded* antialiasing
jitter: pixels at Δ≤16 are free, pixels above it count against the existing
0.05 % budget, all differing pixels against 0.25 %, and any pixel at Δ≥64
fails outright. Each accepted golden prints a `GoldenDiffStats(…)` line, so
drift stays visible in the log.

Real regressions still fail. `app/test/support/golden_comparator_test.dart`
proves a 1 px layout shift (1,642–4,422 changed pixels on these frames, 10–27×
the budget), a broad low-contrast tint, a single gross pixel, and excessive
low-delta noise are all rejected. Measurements, thresholds and the maintainer
workflow are in
[`QA.md`](QA.md#golden-baselines-vs-host-os-policy-settled-2026-11-17).

### Android emulator validation (2026-11-03)

Android toolchain is now complete on this machine: SDK 36 with `emulator`
37.2.13, a Pixel 7 / Android 15 (API 35) arm64-v8a AVD, and all licences
accepted. Setup commands are in [`QA.md`](QA.md#android-emulator-setup-2026-11-03).

```bash
flutter devices
# … sdk gphone64 arm64 (mobile) • emulator-5554 • android-arm64 • Android 15 (API 35) (emulator)

cd app && flutter test integration_test -d emulator-5554
# Built build/app/outputs/flutter-apk/app-debug.apk
# 00:41 +1: happy path: prompt -> tool approval -> steer -> final answer
# 00:41 +1: All tests passed!
```

The integration suite passes on the emulator. The manual matrix in `QA.md` was
executed as far as the emulator allows: **1 pass** (token persisted across app
restart), **2 fails** (kill/restore bridge does not auto-resync and the offline
Retry button is a no-op; background 5 min → foreground lands on the Pairing
screen), and **7 not run** because they need a camera QR, mDNS through the
emulator NAT, a cellular radio, or a live model turn. The per-row evidence and
follow-ups are recorded in `QA.md`.

### Test-count reconciliation

The three counts in this repo are historical, not contradictory. Each was
re-measured by extracting that commit with `git archive` and running
`flutter test` in it:

| Source | Count | What it measured |
|---|---|---|
| `BUILD.md`, before this update | 215 | the tree when this file was written, 2026-10-25; that same day's commits `230df99` and `81e282d` already measured 217 |
| `README.md`, before this update | 244 | commit `1ac4bbd` (desktop parity), 2026-10-26 — 244 confirmed |
| HEAD `279f08f` | 267 | the tree when this reconciliation was written |
| HEAD `f93a3f3` + THE-191 | **315** | current, 2026-12-05 — `flutter test` printed `+315: All tests passed!` on macOS 27.2 / Flutter 3.47.5 |

THE-191 added six tests (manual TLS/pin validation and three widget tests over
the real pairing → registry path); the rest of the 267 → 315 growth came from
on-device LFM3, cron and settings coverage landed after `279f08f`.

`279f08f` closed the 244 → 267 gap (alerts, backdrop, cron run history):
`cron_alert_test`, `notification_service_test`, `cron_run_history_test`, plus
new `composer_send`, `user_echo` and `splash` cases. Goldens are the bulk of
the suite — 86 of the 267.

Release APKs are built at `app/build/app/outputs/flutter-apk/`
(`app-arm64-v8a-release.apk` ≈ 31 MB).

## CI

GitHub Actions, repository `hamishfromatech/a-coder-mobile` (**public**, default
branch `main`).

- `.github/workflows/mobile.yml` — `macos-26` for `flutter` (Flutter pinned
  `3.47.5`): `flutter analyze` + `flutter test --coverage`, uploads `lcov.info`
  and, on failure, golden diffs (14-day retention). A second `android` job runs
  on `ubuntu-latest`: `flutter build apk --debug`, which proves the Android app
  compiles without signing material.
- `.github/workflows/ios.yml` — `macos-26` (Xcode 26 SDK is required by
  `connectivity_plus`), builds an unsigned IPA, uploads it for 14 days. It now
  also triggers on PRs without a `paths:` filter; a cheap `changes` gate on
  `ubuntu-latest` decides whether the macOS build must run, so the check can
  never stay pending while Dart-only PRs do not spend macOS minutes.
- Goldens are rasteriser-sensitive. `app/test/flutter_test_config.dart`
  tolerates ≤0.05% differing pixels so macOS point updates cannot make CI
  flaky; keep it small and regenerate goldens only on macOS 26.
- All workflows have `permissions: contents: read` and concurrency
  cancel-in-progress.
- **Branch protection is enabled on `main`** (2026-11-03): required check
  `mobile / flutter` with up-to-date branches, 1 approving review, dismiss
  stale approvals, approval of the most recent push, conversation resolution,
  linear history, no force-push and no deletion, enforced for administrators.
  Direct pushes to `main` are therefore rejected for everyone. Required checks
  are `mobile / flutter`, `mobile / android` and `iOS build / unsigned-ipa`
  (added 2026-11-03 after both new jobs passed on `main` at `e56fed2`).
- Public-repo Actions minutes on standard runners are free, so the macOS 10×
  private-repo multiplier no longer applies.
- **`LICENSE` is MIT + A-Tech dual terms** (decided 2026-11-02T14:59:32Z), the
  same structure as `a-coder-cli`. `README.md` carries a short License section
  that defers to the full text (`LICENSE` is the authoritative copy).

## Remaining

1. **Device/E2E validation** — Android is now set up and the integration suite
   passes on the emulator (see *Android emulator validation* above). Two matrix
   rows failed on the emulator and need fixes before the matrix can be called
   green: the offline home's Retry button is a no-op, and the app does not
   resync after the bridge returns or after a long background. iOS still has no
   simulator because full Xcode is not installed (see *Xcode blocker* above),
   and the QR/discovery/cellular/live-turn rows still need a physical device.
   iOS is on the release gate: v1 2026-12-12, RC 2026-12-10, with THE-48 as the
   device-QA dependent and the signed archive behind the same install.
2. **Push relay** — **deferred post-v1** by the board on 2026-11-17 (nothing
   past 2026-12-12; LAN-only path stays). `plan/11-push-relay-spike.md` now
   holds the implementable design (endpoints, HMAC registration, coalescing,
   dedupe, revocation) for the post-v1 milestone. Implementation requires a
   new milestone scope and explicit board approval; it is not started.
3. **Bridge branch** — `wss://` and hardening live on
   `feat/mobile-bridge-perf` (`0ccc0f288`); merge into the active CLI branch
   when ready.
4. **On-device LFM3 follow-ups** (not v1 blockers unless THE-48 says
   otherwise): physical-device token/s and thermal measurements (THE-48);
   video input (the Dart binding rejects video parts, native llama.cpp path
   needed); model voice selection for TTS (language is exposed, voice is not);
   iOS on-device engine (not wired in this pass); no checksum/size verification
   on model downloads (HuggingFace resolve URLs are trusted over HTTPS).
5. **Repo hosting** — pushed to `github.com/hamishfromatech/a-coder-mobile`
   (**public**, `main`); CI green and branch protection enforced. The Android
   compile job, iOS PR guard, and `LICENSE` landed through PR #1 (squash
   `e56fed2`), because `main` no longer accepts direct pushes. All three CI
   checks are now required.
