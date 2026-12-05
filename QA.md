# A-Coder Mobile — QA & Test Guide

## Run commands
- Unit/widget/golden headless: `cd app && flutter pub get && flutter test test/support test/golden`
- Full suite: `cd app && flutter test`
- Analyze: `cd app && flutter analyze`
- Regenerate goldens: `cd app && flutter test --update-goldens test/golden` (macOS 26 + Flutter 3.47.5 only — see *Golden baselines vs host OS*)
- Integration (device/emulator): `cd app && flutter test integration_test -d emulator-5554` (requires a connected device; fake server binds 127.0.0.1 inside the test process)
- Read integration test help: `cd app && flutter test integration_test --help`

### Android emulator setup (2026-11-03)

```bash
export ANDROID_SDK_ROOT=/opt/homebrew/share/android-commandlinetools
export PATH="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"

# One-time: emulator package + Android 15 (API 35) arm64 system image
sdkmanager "emulator" "system-images;android-35;google_apis;arm64-v8a"
avdmanager create avd -n acoder_pixel_api35 \
  -k "system-images;android-35;google_apis;arm64-v8a" -d pixel_7 --force

# Boot headless. The default 2 GB heap crashed twice during long E2E runs;
# 4 GB was stable for boots and test installs.
emulator -avd acoder_pixel_api35 -no-window -no-audio -no-boot-anim -no-snapshot \
  -memory 4096 -gpu swiftshader_indirect &
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = "1" ]; do sleep 5; done
flutter devices   # sdk gphone64 arm64 • emulator-5554 • Android 15 (API 35)
```

Pair without the QR camera using the debug seed (the emulator reaches the host
loopback as `10.0.2.2`):

```bash
flutter run -d emulator-5554 \
  --dart-define=SEED_HOST_IP=10.0.2.2 \
  --dart-define=SEED_HOST_PORT=8787 \
  --dart-define=SEED_HOST_TOKEN=<token printed by `a-coder-cli serve`>
```

## CI compile coverage
- `mobile / flutter` (macOS, Flutter `3.47.5`) — analyze + the full test suite.
- `mobile / android` (`ubuntu-latest`) — `flutter build apk --debug`, a compile
  check that needs no signing material.
- `iOS build / unsigned-ipa` (macOS, Xcode 26) — unsigned IPA. On PRs a
  `changes` gate skips the macOS build unless iOS-native, plugin/dependency, or
  Dart paths changed; a skipped job reports success, so the check never pends.
- Branch protection on `main` requires `mobile / flutter`, `mobile / android`
  and `iOS build / unsigned-ipa`, plus one approving review, with up-to-date
  branches and no direct pushes.

## Test matrix
### Unit & Widget
- Wire codec, event router fixtures, connection state (existing `test/`).

### Golden
- Deterministic component goldens under `app/test/golden/` with real fonts
  loaded by `test/support/load_fonts.dart` (SDK Roboto + Material Icons +
  bundled JetBrains Mono); `disableAnimations` set in the harness.
- Sizes: 320x640, 390x844, 430x932; dark + light.

### Golden baselines vs host OS (policy settled 2026-11-17)

**Baselines are owned by macOS 26.** CI runs the golden job on `macos-26` with
Flutter pinned `3.47.5` (`.github/workflows/mobile.yml`), and the PNGs under
`app/test/golden/` are what that job produced. Regenerate them only there.

The build host was upgraded from macOS 26.5.1 to **macOS 27.2 (26B123)** and
nine golden cases drifted by 0.053–0.084 % of pixels (142–242 px per frame).
The drift is the rasteriser, not the branch: `main` at `74a0bc1` in a clean
`git worktree` fails the same files with identical counts, and the two
`pairing_manual` baselines regenerated here on 2026-11-04 drift too.

Measured 2026-11-17 on macOS 27.2 (26B123), Flutter 3.47.5 — the nine cases
that crossed the old 0.05 % budget and failed:

| Golden | Diff px | % | max Δ/channel | px Δ>16 | specks |
|---|---|---|---|---|---|
| approval_card_390x844_dark | 192 | 0.058 | 39 | 6 | 123 |
| approval_card_390x844_light | 192 | 0.058 | 42 | 7 | 123 |
| empty_state_320x640_dark | 142 | 0.069 | 12 | 0 | 102 |
| empty_state_320x640_light | 173 | 0.084 | 14 | 0 | 103 |
| empty_state_390x844_light | 173 | 0.053 | 14 | 0 | 103 |
| pairing_manual_390x844_dark | 194 | 0.059 | 29 | 3 | 134 |
| pairing_manual_390x844_light | 195 | 0.059 | 30 | 6 | 134 |
| session_row_populated_390x844_dark | 242 | 0.074 | 34 | 6 | 151 |
| session_row_populated_390x844_light | 242 | 0.074 | 28 | 4 | 148 |

Every differing pixel sat within 1 px of a >24/255 luminance edge, and the
diffs formed 102–151 disconnected specks (largest 28 px): text antialiasing,
not layout or colour. For contrast, shifting any of these frames by a single
pixel changes 1,642–4,422 pixels by >16 — 10–27× the budget, in connected runs.

The drift is wider than the failures suggested: 39 further goldens drift by
0.007–0.049 %, under the old budget and therefore silently accepted. Across all
48 affected goldens no frame has more than 7 pixels above Δ16 and none has a
pixel at Δ64.

**Baseline provenance — `session_row_populated_*` (THE-46):** the two session
row baselines were produced on this **macOS 27.2** build host on 2026-11-03/04,
not on `macos-26`. They are exactly the frames listed in the drift table above
(242 px / 0.074 % each), which the comparator accepts as host antialiasing
jitter, so the suite is green here and expected green in CI. Under the policy
below they are still off-host baselines and need one `macos-26` regeneration
pass (Flutter 3.47.5) at the next baseline refresh; do not refresh them with a
local `--update-goldens`. The `ListTile` title/subtitle Roboto pin added for
these goldens lives in the test harness only; production theming and rendering
are unchanged.

**Policy** (`app/test/support/golden_comparator.dart`):

- Pixels whose largest channel delta is ≤ 16 count as antialiasing noise.
- Pixels above 16 must stay within 0.05 % of the frame (the long-standing
  budget), and all differing pixels within 0.25 % of it.
- Any pixel at Δ≥64 fails outright.

Calibration tests (`app/test/support/golden_comparator_test.dart`) pin the
behaviour: a 1 px layout shift, a broad low-contrast tint, a single gross
pixel and excessive low-delta noise all still fail.

**If your host is not macOS 26:** run `flutter test` normally. Accepted drift
prints `Golden "….png": GoldenDiffStats(…) — accepted as host antialiasing
jitter` and the suite stays green. If a golden still fails:

1. Inspect `app/test/golden/failures/`: `*_isolatedDiff.png` shows the changed
   pixels, `*_maskedDiff.png` overlays them on the baseline.
2. A moved box, a colour change or a different glyph is a real regression.
   Fix the code; do not accept it.
3. If it is host drift beyond the bounds above, record the measurement in the
   commit and change the thresholds deliberately in the same change. Do not
   run `--update-goldens` off the baseline host: refreshing baselines on a
   non-macOS-26 host moves the mismatch into CI.

**Regenerating baselines** (macOS 26 + Flutter 3.47.5 only):

```bash
cd app && flutter test --update-goldens test/golden
```

### On-device LFM3 (branch `feat/on-device-lfm3`)

Automated coverage (headless, no model or device needed):

| Area | Test |
|---|---|
| Download-progress typing (`int` → `double`) | `test/features/local/local_chat_state_test.dart` |
| Thinking split: inline thinking-close marker, channel thinking, no marker | same file |
| Transcript round-trip + legacy entries without `thinking` | `test/features/local/local_transcript_test.dart` |
| Model catalogue specs (files, `mmproj`, URLs, license) | none — compile-time constants only |

Not covered automatically, by design: loading a real GGUF, generation,
LFM3 TTS, model download/import I/O, the recorder, and the OS permission
prompts. Those need a physical arm64 device with the model files (THE-48):

| Check | Expected |
|---|---|
| Import Omni (`gguf` + `mmproj`) then load | model loads, first token < 10 s on a recent phone |
| Text turn | streaming text, collapsible Thinking, markdown + code copy |
| Voice turn (first mic tap) | Android/iOS permission prompt, 16 kHz recording, Cancel/Send, text answer + speech |
| Image turn | gallery pick, caption preview, answer describes the image |
| Speech language switch | reply speech changes language; setting survives restart |
| Restart app | transcript restored; reloading the model re-feeds prior turns |
| Delete model from the hub | both files removed, hub shows not installed; the transcript survives hub deletion (only the chat screen's delete and New chat clear it) |
| Thermal / battery / tokens per second | recorded for the release notes; no throttling cliff in a 10-minute chat |

### Integration
- Happy path in `app/integration_test/happy_path_test.dart` against the fake
  bridge server.

### Bridge (CLI `serve`) checks
Recorded 2026-11-03 against CLI merge `dad9a9dbc` (source `0ccc0f288`,
`feat/desktop-unified-release`):

- `cd packages/coding-agent && npm test -- test/serve` — 11 files passed,
  1 skipped; 55 tests passed, 4 skipped.
- `npx tsgo --noEmit` — clean; `biome check` on the changed `src/serve` files —
  clean.
- TLS wiring smoke (`node src/cli.ts serve --bind 127.0.0.1 --port 8799
  --no-auth --no-announce --tls-cert test/serve/fixtures/tls-cert.pem
  --tls-key test/serve/fixtures/tls-key.pem`): banner printed `wss://` + the
  SHA-256 pin, `https://…/health` returned 200, a `wss://` client connected,
  spawned the engine, and answered `{"type":"get_state"}`.
- App side: `cd app && flutter analyze` — no issues; `flutter test` —
  267 tests passed.

Still manual: pairing the Flutter app on a physical device over `wss://` and
completing one turn (below).

### Manual device matrix — Android (executed 2026-11-03)

Run against app `1.0.0+1` (debug, arm64), **Android 15 / API 35**, Pixel 7 AVD
`acoder_pixel_api35`, bridge `a-coder-cli serve` 0.80.193 on the host. iOS is
still unexecuted — it is blocked on full Xcode (THE-38). The iOS pre-flight
below is the part that can be checked without Xcode.

| Check | Result | Evidence / reason |
|---|---|---|
| QR pair | not run | The emulator has no camera for the terminal QR; pairing was exercised through the manual-entry path and the `SEED_HOST_*` debug seed. The scanner itself is covered by widget goldens only. |
| TLS (`wss://`) pair with pinned cert | not run | The **manual-entry** pass now exists (THE-191, 2026-12-05): the Manual tab can send `tls:true` + a pin, so this row no longer needs a camera. Still unexecuted — needs a build containing the fix and a `serve --tls-cert` bridge. |
| Discovery list | not run | The emulator's NAT does not forward the host's mDNS (`_a-coder._tcp`), so the list cannot populate from this AVD. Needs a physical device on the LAN. |
| Streaming 10-min turn, screen off/on | not run | Needs a live model turn against the bridge; no provider was configured for this run. |
| Wi-Fi ↔ cellular switch | not run | The AVD has no cellular radio; airplane/Wi-Fi toggles do not exercise the reconnect-on-network-change row. |
| Kill/restore bridge | **FAIL** | Killing the bridge renders the offline state (red dot, "Offline — reconnect to load sessions"). After the bridge restarted the app did **not** reconnect within 55 s, and the **Retry button is a no-op** — `onRetry: _noop` at `lib/features/sessions/screens/home_screen.dart:366`. |
| Approval card w/ 20s timeout | not run | Needs a live permission-gated tool call from a real engine turn. |
| 2 MB bash output tool card | not run | Same — needs a live engine turn emitting 2 MB of tool output. |
| Background 5min → foreground | **FAIL** | After 5 minutes backgrounded the app returned to the **Pairing screen**, not a resynced home; reproduced after a cold emulator restart too. The emulator also died twice during this session (2 GB heap), so re-run on the 4 GB profile and a physical device before treating this as purely an app defect. |
| Token persisted (app restart, no re-pair) | **PASS** | `adb shell am force-stop` + relaunch reconnected to the same host with no re-pairing; the token survived in Android Keystore. |
| Rotate token → old client 401 | not run | Not reached — the emulator crashed before this row could be executed. |

**Follow-ups from the two failures** (not fixed here; this task is validation):

1. `ErrorState.onRetry` on the offline home is wired to `_noop`, so the user has
   no manual recovery path. Wire it to a forced reconnect/resync.
2. Auto-resync after the bridge returns did not resume within a minute even
   though the backoff chain in `ConnectionManager._scheduleReconnect` is
   unbounded on paper. Needs a device-side debug pass.
3. Background → foreground landed on the Pairing screen instead of resyncing;
   confirm on the 4 GB emulator profile and on a physical device.

### Manual pairing over TLS — fixed 2026-12-05 (THE-191)

Defect 2 of the 2026-12-05 on-device pass against `v1.0.0-rc3`: the Manual tab
hard-coded `tls: false` and had no pin field (`_saveAndEnter(host, port, false,
…, 'Manual — $host')`), so a TLS-only bridge was unreachable unless the user
scanned a QR — which also meant no recovery path when the camera was denied or
the code was damaged. `HostRegistry.wsUrl` therefore built `ws://host:port/rpc`
and the connection failed with a message that said nothing about TLS.

**What changed** (`app/lib/features/pairing/screens/pairing_screen.dart`):

- The Manual tab has a **Use TLS (wss://)** switch, **off by default**, so
  plaintext pairing still saves `tls: false` with no pin, exactly as before.
- With it on, an optional **Certificate pin (optional)** field accepts the
  SHA-256 fingerprint the serve banner prints, colon-separated or bare hex. It
  is passed through `parseFingerprint` on save, which is the same normaliser
  the QR path and `RpcClient`'s `badCertificateCallback` use.
- `validateManualEntry` gains `tls`/`pin` arguments: a malformed pin is refused
  with *"Enter the certificate pin as 64 hex characters (colons optional)"*,
  and a pin entered with TLS off is refused rather than silently dropped.
- Turning the switch off clears the pin, so the form never holds an invisible,
  unvalidatable value.

**Verification — 2026-12-05, macOS 27.2 (26B123), Flutter 3.47.5:**

```bash
cd app
flutter analyze     # No issues found! (ran in 3.4s)
flutter test        # +315: All tests passed!
```

New coverage in `app/test/features/pairing/pairing_test.dart` (10 tests in the
file, 6 new):

- validation: TLS off + empty pin is still valid; TLS on with or without a
  well-formed pin is valid; a pin without TLS and a malformed pin are rejected;
- widget: the manual form persists `tls: true` and the **normalised** pin (a
  colon-separated uppercase pin lands as lowercase bare hex) and the saved host
  builds `wss://192.168.1.10:8788/rpc`;
- widget: the unchanged default still saves `tls: false`, no fingerprint, and
  `ws://…/rpc`;
- widget: a malformed pin shows the error and writes no host.

The widget tests drive the real `PairingScreen` → `HostsNotifier` →
`HostRegistry` path over `SharedPreferences.setMockInitialValues` plus an
in-memory handler for `flutter_secure_storage`'s method channel. That handler
is required, not cosmetic: with no platform implementation the reply never
arrives under `flutter test`, so awaiting the token write parks the pairing
flow on the spinner forever (see *Known gaps*).

**Not covered:** no golden renders the manual form (see *Known gaps*), and the
on-device row above is still unexecuted.

### Physical install — Nothing Phone 2a (reported 2026-11-26, operator)

The operator installed the published `v1.0.0-rc1` release APK on a **Nothing
Phone 2a running Android 17** and reported one defect. Recorded verbatim in
substance: installed successfully; connected to the bridge; **the device does
not appear in the desktop Mobile access registry**.

| Check | Result |
|---|---|
| Install the published APK on hardware | **PASS** — Nothing Phone 2a, Android 17 |
| Launch / connect to `serve` | **PASS** (implied by the registry observation) |
| Device listed in desktop Settings → Mobile access | **FAIL** — empty registry (root cause: app sent no device identity; fixed 2026-11-27, see below) |
| One end-to-end turn on hardware | not reported |

### `v1.0.0-rc2` — the rebuild that carries the fix (2026-11-27)

The defect above is fixed and the artifact rebuilt. rc1 cannot be used for the
registry rows, because it does not send device identity at all; **use rc3**
(rc2 also carries the fix, but rc3 is the build with matching numbers).

| Fact | Value |
|---|---|
| Release | <https://github.com/hamishfromatech/a-coder-mobile/releases/tag/v1.0.0-rc2> (pre-release) |
| Commit | `3758525` (`main`, PR #8) |
| APK | `acoder-mobile-1.0.0-rc2.apk`, `versionCode` **2**, 126,544,323 B, `sha256:ef40ac58…405d` |
| Signing | upload key `de28f41d…` — same key as rc1, so it installs **over** rc1 with no uninstall |
| iOS | `acoder-mobile-1.0.0-rc2-unsigned.ipa`, unsigned, from CI at `3758525` |

Install rc2 before running anything below. If the old rc1 build is still on the
phone, rc2 replaces it; pairing data and settings are kept.

**Registry regression — run on `v1.0.0-rc2`** — this is the row that was
missing from every earlier matrix, because the bridge-side registry had never
been exercised from the app:

1. Pair the phone, then open desktop **Settings → Mobile access**.
2. Within ~5 s (the card polls `serve/clients.json` every 5 000 ms) the phone
   must appear as `Android phone (xxxx)` with platform `Android` and
   "Last seen …".
3. Tap **Remove**; the phone's next reconnect must be refused (`401 device
   revoked`, app shows the connection error) and must not re-appear in the list.
4. Re-pair with the token to confirm the remove is about the device id, not the
   token (the token keeps working for other/new devices).

Automated coverage for the fix (no device needed):
`app/test/core/connection/device_identity_test.dart` (id is generated once,
persists, and matches the bridge's `[A-Za-z0-9._:-]{1,128}` rule) and
`app/test/core/connection/rpc_client_device_headers_test.dart` (the upgrade
carries `x-acoder-device-id` / `-name` / `-platform` beside the bearer token).

### `v1.0.0-rc3` — the QA build (2026-12-01)

rc3 is a rebuild of rc2's code with matching build numbers on both platforms
(Android `versionCode` 3, iOS `CFBundleVersion` 3 — gap 16). It contains **no
behavioural change** over rc2. Use rc3 for every row below.

| Fact | Value |
|---|---|
| Release | <https://github.com/hamishfromatech/a-coder-mobile/releases/tag/v1.0.0-rc3> (pre-release) |
| Commit | `a37e21d` (`main`, PR #10) |
| APK | `acoder-mobile-1.0.0-rc3.apk`, `versionCode` **3**, 126,544,323 B, `sha256:3dc5107e…73c5` |
| Signing | upload key `de28f41d…` — same key as rc1/rc2, installs over either with no uninstall |
| iOS | `acoder-mobile-1.0.0-rc3-unsigned.ipa`, build **3**, unsigned, 17,805,986 B, `sha256:6380f383…e8a2` |
| Checksums | `SHA256SUMS` on the release |

**The identity fix is in rc2 and rc3 — verified without a phone.** On 2026-12-01
the installed bridge (`0.80.214`) was driven directly: an upgrade to `/rpc`
carrying `x-acoder-device-id` / `-name` / `-platform` returned `101` and wrote
`~/.a-coder/cli/agent/serve/clients.json` — the desktop's read path — with the
device record; the same upgrade without the headers wrote nothing. The empty
registry the operator saw was **rc1**, which predates the fix. What is still
unproven on hardware is the row list above, executed against rc3 on the phone.

### iOS device matrix — pre-flight only (2026-11-17)

Nothing below has been executed. Xcode is installed and selected (THE-38 closed
2026-11-17: **Xcode 27.2**, iOS SDK 27.2, licence accepted, simulator runtimes
27.2); what is missing is a **physical iPhone** and Apple signing material —
there is no Apple Developer account by the channel decision (`8400bb25`), so
this matrix stays pre-flight for v1. The static half is done, so a device run
should not fail on a missing `Info.plist` string:

- `app/ios/Runner/Info.plist` declares `NSCameraUsageDescription`
  (`mobile_scanner`), `NSPhotoLibraryUsageDescription` (`image_picker`),
  `NSMicrophoneUsageDescription` (`record` — added 2026-11-17),
  `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_a-coder._tcp`) and
  `NSAppTransportSecurity → NSAllowsLocalNetworking`.
- `plutil -lint app/ios/Runner/Info.plist` passes.
- Deployment target `15.0`; bundle id `dev.acoder.mobile.acoderMobile`.
- `app/ios/Podfile.lock` has no `record` pod yet; the first `pod install` after
  Xcode is installed regenerates it. Expect that before the first build — it is
  not a failure.

| Check | Expected | Status |
|---|---|---|
| Voice message: first mic tap | iOS permission prompt appears, recording starts, no app termination | not run |
| Voice message: mic denied | `Microphone permission is required` snackbar, no crash | not run |
| QR pair | camera prompt, scan pairs the host | not run |
| Discovery | host appears via `_a-coder._tcp` on the LAN | not run |
| `ws://` LAN connect | permitted by `NSAllowsLocalNetworking` | not run |
| Signed archive installs on device | archive + provisioning complete | not run |
| TestFlight upload | uploads; App Store Connect asks export compliance (`ITSAppUsesNonExemptEncryption` unset) | not run |

## Known gaps requiring app/lib hooks (not implemented here)
- Injectable transport / secure-storage seam: full pairing→home→chat driving in
  `flutter test` is blocked by `HostRegistry`'s direct `FlutterSecureStorage`
  and `SharedPreferences` usage. The headless E2E exercises the transport
  protocol against the fake server but cannot pump the real `PairingScreen`
  flow without platform mocks.
- Chat bubbles (user/assistant/thinking), the approval card, the queue card and
  the jump-to-latest pill are now public and covered by deterministic goldens
  (`test/golden/components_golden_test.dart`, 390x844 dark/light).
- Home session row is a public `SessionRow`
  (`app/lib/features/sessions/widgets/session_row.dart`) with 390x844
  dark/light goldens and widget tests in
  `test/golden/session_row_golden_test.dart`; `HomeScreen`'s empty-list copy is
  asserted in `test/features/sessions/home_screen_test.dart`, and the generic
  `EmptyState` golden still covers the visual.
- Settings screen sections are covered by **widget tests, not goldens**
  (`app/test/features/settings/settings_widget_test.dart`, THE-45,
  commit `74a0bc1`). The `settingsProviderWith(prefs:, initial:)` /
  `SettingsNotifier(prefs:, initial:)` seam lets the real `SettingsScreen`
  render Appearance, Alerts and About over in-memory prefs and exercises every
  persisted setter; production still resolves the shared
  `SharedPreferences.getInstance()` through the default `settingsProvider`.
  No golden was added on purpose: baselines are owned by the macOS 26 golden
  host (*Golden baselines vs host OS*) and the screen is stateful over host and
  session providers. `SettingsNotifier` also guards its async `_load()` with
  `if (state == _initial)`, which is an identity check today because
  `AppSettings` has no `operator ==`; if value equality is ever added, switch
  that guard to `identical(state, _initial)`.
- Pairing manual-form goldens are misnamed: `pairing_manual_*` taps **Manual**
  but pumps only 100 ms, which is shorter than the TabBarView animation, so the
  frame captured is the **Scan QR** tab (confirmed by inspecting the PNG on
  2026-12-05). The manual form is therefore covered only by widget tests
  (`test/features/pairing/pairing_test.dart`); fixing the golden needs a
  `pumpAndSettle` after the tab tap and a baseline regenerated on macOS 26.
  Because the captured frame is the scan tab, THE-191's added TLS row does not
  change these two baselines.
- `flutter_secure_storage`'s channel (`plugins.it_nomads.com/flutter_secure_storage`)
  has no handler under `flutter test`, and the unresolved reply **hangs** the
  call rather than throwing: any widget test that reaches
  `HostRegistry.saveHost` without a mock handler waits forever on the token
  write. `_safeSecure`'s `catch` cannot help because nothing throws. Mock the
  channel (as the pairing widget tests do) or add an injectable secure-storage
  seam. This is a test-harness hazard, not a shipped-app defect — Android
  Keystore and the iOS Keychain provide the implementation.
- Pairing manual-form goldens emit a `MissingPluginException` during teardown
  because the scan tab instantiates `MobileScanner` without a platform impl
  in the test runner; the golden pixels are still produced and compared.
- Streaming/permission timing in integration tests relies on fake server
  scripted delays; UI-level approval swipe is verified manually per matrix.
EOF