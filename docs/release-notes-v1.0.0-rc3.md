# A-Coder Mobile v1.0.0-rc3 — release notes

A-Coder Mobile is the phone client for the A-Coder bridge: pair with the machine
running `a-coder-cli serve`, then read sessions, send prompts, watch responses
stream in, and answer approval requests from the phone.

This is the **third release candidate** for v1.0.0. It supersedes `v1.0.0-rc2`
(build 2). rc2 introduced the device-identity fix; rc3 rebuilds it from `main`
with matching build numbers on both platforms.

## What changed since rc2

| Change | Effect |
|---|---|
| **Build number is now 3 on both platforms** | rc2 shipped Android `versionCode` 2 against iOS `CFBundleVersion` 1, so the two downloads could not be told apart by build. Both are now **3** (gap 16). |
| Rebuilt from `main` at `a37e21d` | The artifact is produced from the released tree, not a side branch. |

**No app behaviour changed in rc3.** The device-identity fix that rc2 shipped is
verified present and working: the app sends `x-acoder-device-id/-name/-platform`
on the `rpc` upgrade, and the bridge writes `~/.a-coder/cli/agent/serve/clients.json`
— the exact file the desktop app reads — so the phone appears in
**Settings → Mobile access**. That was confirmed at protocol level on
2026-12-01 against bridge `0.80.214`.

## Downloads

| Platform | File | Notes |
|---|---|---|
| Android | `acoder-mobile-1.0.0-rc3.apk` | Universal APK (arm64-v8a, armeabi-v7a, x86_64). `versionCode` **3**, `versionName` 1.0.0. Android 7.0 (API 24) or newer. |
| iOS | `acoder-mobile-1.0.0-rc3-unsigned.ipa` | **Unsigned.** iOS 15.0 or newer. Needs sideloading — see below. |
| Both | `SHA256SUMS` | Verify before installing. |

```
3dc5107ef4d22470e444aea7622da47c4dde2e639e9e189ab4af1e81187a73c5  acoder-mobile-1.0.0-rc3.apk
6380f383f51df6a6cfb99c0af39392e7378d410088bc28b3966eaa11f6c7e8a2  acoder-mobile-1.0.0-rc3-unsigned.ipa
```

Both files are built from the released tree at commit `a37e21d` on `main`
(`git diff --quiet 549b46d a37e21d` is empty — the built tree and the release
commit are identical). The APK was built locally and signed with the release
upload key; the IPA is the CI `unsigned-ipa` artifact.

## Installing on Android

1. Download `acoder-mobile-1.0.0-rc3.apk` and `SHA256SUMS`.
2. Optionally verify: `shasum -a 256 -c SHA256SUMS` (macOS/Linux) or
   `certutil -hashfile acoder-mobile-1.0.0-rc3.apk SHA256` (Windows).
3. Open the file on the phone. Android will ask you to allow installing from
   this source (browser or file manager) — allow it for this install only.
4. Play Protect may show a "scan" prompt for an app installed outside Play;
   choose to install anyway.

rc3 is signed by the same upload key as rc1/rc2, so it upgrades in place: no
uninstall, and the pairing and stored sessions survive.

## Installing on iOS (unsigned, sideload only)

There is no Apple Developer account for this project, so the IPA is **not
signed** and cannot be installed by double-clicking or from a store. Options are
AltStore/Sideloadly with a free Apple ID (7-day expiry), or build from source
with Xcode. iOS ships pairing + chat in v1; on-device models are Android-only.

## What's in v1

- **Pairing over the local network** with `wss://` and certificate pinning, via
  QR capture or a pasted host/pin.
- **Sessions and streaming chat** — browse the bridge's sessions, send a prompt,
  watch the reply stream token by token, stop a turn.
- **Approvals** — surface pending approval requests and answer them from the
  phone.
- **On-device models (Android only in v1)** — the LFM3 features: text chat,
  voice chat, Omni multimodal input, model hub and downloads, an image composer,
  speech languages and persistent transcripts. No desktop bridge needed.
- **Settings** — host management, pairing controls, appearance.

## Known limitations

- **Tool cards need a bridge that carries the tool-lifecycle fix.** Bridges up
  to and including `0.80.202` do not send `tool_execution_*` frames to clients
  that present no capability contract, so a running tool has no card. The fix is
  committed in the CLI source (THE-125) but is not in a released bridge. No app
  update is needed once the bridge includes it.
- **On-device models are Android-only in v1.** iOS ships pairing + chat.
- **The device label is generic** — `Android phone (xxxx)` — because the app
  ships no device-model plugin. The four-character suffix distinguishes phones.

## Verification

| Check | Result |
|---|---|
| `cd app && flutter analyze` | `No issues found!` (local, 3.0 s; CI 16.5 s) |
| `cd app && flutter test --concurrency=2` | **309 tests passed** (local and CI) |
| CI on the PR head | `flutter`, `android`, `unsigned-ipa`, `changes` all green |
| APK identity | `dev.acoder.mobile` 1.0.0, versionCode 3, minSdk 24, targetSdk 36 |
| APK signer | upload key `de28f41d…`, `apksigner verify` exit 0 |
| IPA identity | `dev.acoder.mobile.acoderMobile` 1.0.0 (3), unsigned |

A physical-device pass on rc3 is the remaining v1 gate. rc1 installed and
launched on a **Nothing Phone 2a (Android 17)**; rc2 and rc3 have not yet been
observed on hardware.
