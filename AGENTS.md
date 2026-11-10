# AGENTS.md

Guidance for coding agents working in this repo. The project is a small,
single-purpose Wear OS app — keep changes tight and always run the gates.

## What this is

Flutter Wear OS app that unlocks market4u pickup-machine doors over BLE.
One screen, one button. The BLE protocol is fully documented in
`docs/protocol-spec.md` — read it before touching anything BLE-related.

Hard protocol facts (do not "improve" these without a device to test against):

- Device match: advertised name contains `market4u`, case-insensitive
- Service `FFE0`, characteristic `FFE1` (16-bit UUIDs)
- Payload: **ASCII string** of `30000 + doorNumber` (`"30000"` = main door),
  written **with response** (the original app changed from write-without-
  response to with-response in the Flutter rewrite)
- No bonding, no MTU request, no notification subscription — nothing else is
  part of the sequence
- Doors `30001`/`30002` are age-restricted on the machine side and are
  intentionally NOT in the app's happy path

## Environment

- macOS host, Homebrew. `JAVA_HOME` must be exported in EVERY shell running
  flutter/gradle: `export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home`
- Toolchain installed via: `brew install --cask flutter openjdk@17`
- Android SDK at `~/Library/Android/sdk`; emulators and adb live there

## Gates before any commit

1. `flutter analyze` — must be **clean** (zero issues). FBP 2.x has breaking
   API changes that analyze catches; never skip this.
2. `flutter test` — acceptance tests in `test/acceptance_test.dart` must pass.
   They encode the shipped regressions: layout centering (A1/A2), shape
   override precedence (A3), UUID normalization (A4). If you change layout or
   BLE matching, extend these tests ATDD-style: write the failing test on the
   current code first, then fix.
3. `flutter build apk --release --target-platform android-arm --split-per-abi`
   must succeed before declaring the build works.

## Known pitfalls (all bit us once)

- **flutter_blue_plus 2.x**: `device.connect()` REQUIRES
  `license: License.nonprofit` (free for personal use) — plain
  `connect(timeout: ...)` is a compile error.
- **`Guid.str()` is variable-length**: 16-bit UUIDs come back as `"ffe0"`,
  128-bit as the full string. Never `substring(4, 8)` — use `shortUuid()` in
  `lib/main.dart`. The on-device crash `RangeError (end): Invalid value: Only
  valid value is 4: 8` was exactly this bug.
- **`FlutterBluePlus.turnOn()` takes no arguments** (older examples pass `{}`).
- **Galaxy Watch hardware is 32-bit userspace** (`armeabi-v7a` abilist) even
  though the SoC is arm64 — an arm64-only APK fails with
  `INSTALL_FAILED_NO_MATCHING_ABIS`. Build/install the v7a split.
- **Round vs squircle**: pixel aspect cannot detect screen shape (both are
  square). Shape comes from `resources.configuration.isScreenRound` via the
  MethodChannel in `MainActivity.kt`, with a user override in Settings
  (`shape` pref, `shared_preferences`) that must always win. Watch Ultra
  reports round despite being a squircle — don't trust the platform value.
- **Don't use the `wear` package**: abandoned, incompatible with the current
  Android Gradle Plugin ("Namespace not specified" build failure).
  MediaQuery + the MethodChannel cover everything.
- **`permission_handler` 13 needs compileSdk 37** — it's pinned in
  `android/app/build.gradle.kts`; don't downgrade to `flutter.compileSdkVersion`.
- **Stacks don't expand by default**: a `Stack` without `StackFit.expand`
  sizes to its widest child and sits top-left. This produced the "layout is
  broken on the watch" bug — A1/A2 guard it.

## Device workflow

- Real devices: sideload via `adb install -r <apk>`. Wear watches flaky over
  WiFi adb — install while the watch is charging with its screen on; if adb
  reports `offline`, disconnect/reconnect the transport, don't hammer install.
- Emulators exist for this repo's shape testing: `ultra480` (480×480
  squircle) and `wearround` (454×454 round) on
  `system-images;android-33;android-wear;arm64-v8a`. Boot headless with
  `-no-window -gpu swiftshader_indirect`; cold start under software rendering
  is slow (~15s) and Wear falls back to the launcher when idle — capture
  screenshots promptly after `am start`. Verify layout by measuring the
  button's pixel bounding box, not by eyeballing screenshots.
- Physical BLE testing only happens on the real watch near a machine; the
  emulator cannot reach BLE. Expect watch UI verification on emulator +
  functional verification on hardware.

## Conventions

- English everywhere (code, comments, commits, UI strings).
- Commit messages: imperative subject, short body when non-obvious; agent
  attribution line for agent-written commits.
- Don't commit local artifacts (`build-log*.txt`, `emulator*.log`, `*.png`
  screenshots, APKs) — they're gitignored; keep it that way.
- `docs/protocol-spec.md` is the source of truth for the wire protocol;
  update it (with evidence) if the protocol changes.
