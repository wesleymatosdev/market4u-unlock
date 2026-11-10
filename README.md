# M4U Unlock (market4u_unlock)

Wear OS door-unlock app for market4u pickup machines. Replaces the market4u
phone app: scan → connect → write the unlock command straight from the watch.

## Protocol

Reverse-engineered from `br.com.mobile.market4u` (Flutter + flutter_blue_plus)
and verified by live replay with nRF Connect. Full spec:
[docs/protocol-spec.md](docs/protocol-spec.md).

- Device: any advertised name containing `market4u` (case-insensitive)
- Service `FFE0`, characteristic `FFE1`
- Payload: ASCII text of `30000 + doorNumber` written with response
  (`30000` = main door, `30001`/`30002` = age-restricted doors — not in the app)
- No pairing, no crypto, static payload

## Features

- One-tap UNLOCK button, round- and squircle-aware (Watch Ultra vs round faces)
- Shape override in Settings (Auto / Round / Square)
- Editable device name and door code, persisted on the watch
- No companion phone app required

## Build

```
flutter pub get
flutter analyze          # gate: must be clean
flutter test             # acceptance tests (see ATDD below)
flutter build apk --release --target-platform android-arm --split-per-abi
```

Wear OS 3+ (`minSdk 30`). Galaxy Watch hardware is 32-bit userspace — install
the `armeabi-v7a` APK (`app-armeabi-v7a-release.apk`), not arm64.

## Testing (ATDD)

`test/acceptance_test.dart` locks the regressions that actually shipped:

- A1 squircle layout: button centered, 88% width on a 480×480 screen
- A2 round layout: button centered, 62% width on a 454×454 screen
- A3 shape override beats the platform's round/square report
- A4 UUID normalization handles both flutter_blue_plus GUID forms
  (`ffe0` and `0000ffe0-0000-1000-8000-00805f9b34fb`)

History: the tests were written against the buggy baseline and failed
(A4 reproduced the on-device `RangeError (end)` crash), then the fixes landed
and the suite went green.

## Note

flutter_blue_plus 2.x requires `license: License.nonprofit` on
`device.connect()` (free for personal/nonprofit use).

---
Generated with Hermes (GLM) — wesleymatosdev/market4u-unlock
