# Market4u Flutter app — BLE unlock protocol spec

Source: blutter dump of libapp.so, br.com.mobile.market4u (Flutter + flutter_blue_plus).
Snapshot: `/Users/wesleymatos/.hermes/cache/scratch/market4u/blutter-out/`

## TL;DR

The payload protocol is **unchanged from the Cordova app**: the ASCII decimal string of
`30000 + doorNumber` is written to characteristic `FFE1` of service `FFE0`
(e.g. `"30000"` = main lock, `"30001"` = door 1). What changed:

- the write is now **write-with-response** (`BmWriteType.withResponse`), not write-without-response;
- **no notification subscription** on FFE1 anywhere in the flow;
- no bonding/pairing, no MTU request;
- device-name filter is simplified to a **single "market4u" substring/regex match** (plus optional expected-MAC match).

## Call chain

```
OpenLockBluetooth::call (0x10c73ac)
  → BluetoothService::connect (0x10c9d28)
      → BluetoothDriver::connect (0x10c9de8)
          → _tryGetFromConnected (systemDevices + validator)   [0x10cd364]
          → _tryGetFromScan (startScan + scanResults + validator) [0x10c9eec]
  → OpenLockBluetooth::sendMessage (0x10c7598)
      → IntParser.call(doorNumber); +30000; toString
      → BluetoothService::send (0x10c7704)
          → BluetoothDriver::send (0x10c7770)
              → BluetoothServiceExtension.getService   → discoverServices, match Guid.str().toUpperCase() == "FFE0" (pp+0x18bf0)
              → FutureBluetoothServiceExtension.getCharacteristic → match "FFE1" (pp+0x18bd8)
              → FutureBluetoothCharacteristicExtension.write (0x10c77fc)
                  → String.codeUnits → BluetoothCharacteristic::write (0x10c7870, flutter_blue_plus)
  → on success: _onUnlockSuccess / on error: _onUnlockError; disconnect via SetDebounce closure (0x10c956c)
```

## 1. Payload — exact bytes written to FFE1

**Payload = ASCII string of `30000 + doorNumber`** (same as the old app). Fully static per door — no timestamp, no token, no transaction id.

Evidence — `OpenLockBluetooth::sendMessage` (asm/market4u_core/src/usecases/open_lock/open_lock_bluetooth.dart):

```
// 0x10c7620: r0 = call()
//     0x10c7620: bl  #0x7822a8  ; IntParser::call          <- parse door number (from OpenLockConnectionArgs)
// 0x10c7624: r17 = 30000
//     0x10c7624: mov x17, #0x7530
// 0x10c7628: add x2, x0, x17                                  <- 30000 + doorNumber
// ...
// 0x10c765c: r0 = GDT[cid_x0 + 0xd1d2]()                      <- int.toString()
// 0x10c76a0: r0 = send()
//     0x10c76a0: bl  #0x10c7704 ; BluetoothService::send       <- send(device, value)
```

Conversion to bytes — `FutureBluetoothCharacteristicExtension.write` (bluetooth_driver_protocol.dart):

```
// 0x10c7838: r0 = CodeUnits()
//     0x10c7838: bl #0x746d04 ; AllocateCodeUnitsStub          <- value.codeUnits (UTF-16 code units = ASCII here)
// 0x10c7850: r0 = write()
//     0x10c7850: bl #0x10c7870 ; BluetoothCharacteristic::write
```

Write mode — `BluetoothCharacteristic::write` (flutter_blue_plus.dart) builds the platform request with a hardcoded write type:

```
// 0x10c793c: r4 = Instance_BmWriteType
//     [pp+0x18b50] Obj!BmWriteType@112f2f1
// objs.txt:  Obj!BmWriteType@112f2f1 : { off_8: int(0x0), off_10: "withResponse" }
// 0x10c7948: r4 = false → field_1b (allowLongWrite = false)
```

So: `characteristic.write(value.codeUnits)` → **Write Type: withResponse** (ATT Write Request), 5-byte ASCII payload for doors 0–9 (e.g. `"30000"`, `"30001"`).

## 2. Scan / connect device filter

No `withServices`-style platform scan filter: `FlutterBluePlus::startScan` is called, then the first matching `ScanResult` is picked from `scanResults` (`Stream::firstWhere`, bluetooth_driver_protocol.dart 0x10c9fbc–0x10c9fdc).

Match predicate (closure 0x10cd09c):

```
// 0x10cd0f0: bl #0x10cd320 ; BluetoothMarket4uValidator::matchByExpectedMacAddress
// 0x10cd0f4: tbnz w0, #4, #0x10cd100          <- MAC match => accept
// 0x10cd104: bl #0x10cd280 ; device.advName
// 0x10cd110: bl #0xac7e2c  ; device.platformName
// 0x10cd120: bl #0x10cd138 ; isExpected(advName, platformName)
```

`BluetoothMarket4uValidator` (asm/market4u_core/src/validators/bluetooth_market4u_validator.dart) — the pattern list is built in the constructor:

```
// 0x10cab28: r16 = "^market4u$"   ; [pp+0x18df8]
// 0x10cab34: r16 = "market4u"     ; [pp+0x125e0]
// → _GrowableList::addAll → field_b (patterns)
```

`isExpected` runs `ListBase::any` over the patterns; the closure (0x10cd1b8) builds `_RegExp(pattern, caseSensitive: true)` per pattern and tests it against `platformName` first, then `advName` (`String.contains(pattern)`).

**Accepted names: any device whose advertised or platform name contains `market4u`** (the `^market4u$` exact pattern is redundant given the substring pattern), or whose MAC equals the expected MAC carried in the connection args (`matchByExpectedMacAddress`, compared when an expected MAC is present).

**Removed vs the old Cordova app:** no `market4u1`, `market4u_other`, `market4urent`, no `mkt<N>_` prefix patterns, **no exclusion of names containing `soft`** — a device named e.g. "softmarket4ux" would now match.

The same validator is used for already-connected devices (`_tryGetFromConnected` → `FlutterBluePlus::systemDevices` → firstWhere, closure 0x10cd930, identical logic).

## 3. Notification subscription

**No.** `setNotifyValue` / `setNotification` / `onValueReceived` exist only as definitions inside `flutter_blue_plus/flutter_blue_plus.dart`; no app code ever calls them. `BluetoothDriver::send` goes straight `getService → getCharacteristic → write` with no subscribe step. The app is fire-and-forget: it never reads a response from the lock.

## 4. Bonding / MTU / timing

- **Bonding/pairing: none.** No `createBond` / `removeBond` anywhere in app code; `connect` is called with only `timeout:` (no `autoConnect`, no pairing options).
- **MTU: none.** No `requestMtu` call in app code (only the library definition).
- **Timing:**
  - `_assertBluetoothIsOn` (0x10ccc78): `FlutterBluePlus.turnOn()`, then `adapterState.where(==on).first.timeout(Duration@1136301)` — **5 s** (`objs.txt`: `Obj!Duration@1136301 off_8: int(0x4c4b40)` = 5,000,000 µs).
  - `_tryGetFromScan`: `scanResults.timeout(...)` then `firstWhere`; `BluetoothDevice::connect(timeout: Duration@1136301)` — **5 s connect timeout** (0x10c9eac/0x10c9eb4, List(7) [..., "timeout", ...]).
  - `OpenLockArgs` carries `Duration@11363f1` = 0x1C9C380 = **30 s** (overall unlock timeout, copied in `OpenLockArgs.copyWith`, open_lock_args.dart 0xabdc4c).
  - `UnlockStore` (0x108a228 closure): after a successful unlock, `Future.delayed(Duration@11362f1)` — **500 ms** (0x7A120 µs) — before emitting `OpenState` (UI state delay, not wire timing).
  - After `send` returns, `sendMessage` registers the disconnect via `SetDebounceProtocol::set` with a `DebounceTag` (0x10c76b4–0x10c76d0); the debounced closure (0x10c956c) calls `BluetoothService::disconnect` → `BluetoothDevice::disconnect`.
  - No explicit sleeps between discoverServices / getCharacteristic / write.

## 5. Dynamic content in payload

None. The only input is the door number from `OpenLockConnectionArgs` (`sendMessage` 3rd param), parsed by `IntParser` and offset by the constant 30000. No UUID/token/timestamp generation in the path (`uuid` package is present in the app but not used here). `UnlockTransactionModel` exists in the codebase but is not part of the BLE write path.

## Replication recipe

1. Scan; pick device whose adv/platform name contains `market4u` (or MAC == expected).
2. `connect(timeout: 5s)`, no bonding, no MTU change.
3. `discoverServices`; find service `FFE0`, characteristic `FFE1`.
4. **Subscribe is NOT needed**; write `str(30000 + doorNumber).codeUnits` with **write-with-response** (e.g. door 0 → `"30000"`, door 1 → `"30001"`).
5. Disconnect (app does it debounced after the write).
