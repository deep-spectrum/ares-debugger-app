# Ares Debugger

Flutter app (Android / iOS) for configuring **Ares** devices over BLE, built on
[flutter_blue_plus](https://pub.dev/packages/flutter_blue_plus).

The flow:

1. **Connect** to a node from the scan screen.
2. **Enumerate** the configuration settings (five today, defined in the
   [spec file](#spec-file)). They're read automatically on connect.
3. **Write** any of them, individually or all at once. Each write is read back
   after a delay (5 s by default) and checked.
4. **Start a session**: request a measurement session, then follow it through
   to live and ended (see [Session control plane](#session-control-plane)).

Everything sent or received is also shown raw in a packet log.

## Ares GATT service

Source: *Ares Service Attribute Table.xlsx*, "Ares Service" tab, encoded in
[`assets/ares_spec.json`](assets/ares_spec.json) (see [Spec file](#spec-file)).
Service UUID `f2765f1d-d570-48cf-a6b7-985ff6af492c`; characteristics share the
same base with the suffix shown.

| Attribute        | UUID    | Properties      | Value                           | Handles: decl / value / CCCD |
|------------------|---------|-----------------|---------------------------------|------------------------------|
| Bandwidth        | `…5f1e` | Write, Indicate | float64, Hz                     | 0x0002 / 0x0003 / 0x0004     |
| Center Frequency | `…5f1f` | Write, Indicate | float64, Hz                     | 0x0005 / 0x0006 / 0x0007     |
| Reference Level  | `…5f20` | Write, Indicate | float64, dBm                    | 0x0008 / 0x0009 / 0x000A     |
| Duration         | `…5f21` | Write, Indicate | uint32, s                       | 0x000B / 0x000C / 0x000D     |
| Description      | `…5f22` | Write, Indicate | NUL-terminated UTF-8 string     | 0x000E / 0x000F / 0x0010     |
| Config Read      | `…5f23` | Write           | uint16 type id                  | 0x0011 / 0x0012 / —          |
| Start            | `…5f25` | Write           | uint32, seconds from now        | 0x0013 / 0x0014 / —          |
| Neighbor Update  | `…5f26` | Notify          | `[uint8 n][{uint16 id, uint8 ready} × n]` | 0x0015 / 0x0016 / 0x0017 |

Handles come from the sheet's Handle column and are for reference only, since
the phone addresses characteristics by UUID. The "Handle of value" lines in the
sheet's Attribute Value column don't match that column after Bandwidth.

### Reading and writing a setting

- **Write**: write the encoded value to the setting's own characteristic.
- **Read**: write the setting's type id (Bandwidth 0, Center Frequency 1,
  Reference Level 2, Duration 3, Description 4) to Config Read. The device
  answers with an indication on **that setting's characteristic**, e.g.
  Bandwidth's value at 0x0003, delivered because the phone enabled
  indications via its CCCD at 0x0004.

The app subscribes to all five on connect and treats *any* indication on them
as the device's current value, whether it answers a read or arrives unasked.
Reads are serialised, so only one is outstanding at a time, and time out after
`configRead.timeoutMs` (3 s).

### Write, then confirm

A write isn't applied when the BLE write completes. The value propagates
asynchronously from the BLE peripheral through the LoRa/BLE driver and Python
to the SM driver. So the app waits **`readBackDelayMs`** (5 s by default; set
in `configRead`, overridable per field) before reading the field back to
confirm it. Anything heard from the device before then isn't judged.

The SM driver checks Center Frequency, Bandwidth and Reference Level against
its bounds and clamps an out-of-range value, sending the clamped value back
up the chain. The app doesn't model clamping yet. It expects the read-back
to equal what was written, and when it differs it shows a warning that the
device may have clamped the value, not an error.

**Firmware requirement:** the five config characteristics must declare the
**Indicate** property, not just Write. Android and iOS both refuse to enable
a CCCD on a characteristic that doesn't. The sheet's declaration rows say
"Properties: Write" only. If a characteristic lacks Indicate, the app still
lets you write it, marks it as not readable, and lists it under the status
card's warnings.

### Description

- Written as UTF-8 **with** the NUL terminator, per the sheet.
- Read back as a NUL-terminated string that may span several indications. The
  app buffers until the NUL, ignores anything after it, and gives up after
  1024 bytes without one (the firmware's `str[1024]`).
- Writes are capped at **511 bytes of text + NUL**. ATT limits one attribute
  value to 512 bytes and Android rejects longer writes, so the full 1024 can't
  be written in one go. Descriptions longer than MTU − 3 use a long (prepared)
  write, which the firmware must support.

### Other assumptions

- Every multi-byte field is **little-endian** (`byteOrder` in the spec file).
- Neighbor `ready` counts as ready only when exactly `1`; other values are
  shown raw.

## Spec file

[`assets/ares_spec.json`](assets/ares_spec.json) defines the GATT layout and
the configuration fields. The Configure tab, the codec and the client are all
built from it, so adding a field or changing its type means editing that file
and rebuilding the APK. Nothing in the code is field-specific.

Top level:

| Key              | Required | Meaning |
|------------------|----------|---------|
| `service`        | yes      | Service UUID (full 128-bit form) |
| `byteOrder`      | no       | `little` (default) or `big`; applies to every multi-byte value |
| `config`         | yes      | List of fields, in display order |
| `configRead`     | no       | `{uuid, type, readBackDelayMs, timeoutMs}`: where a field's `readId` is written to request it. `readBackDelayMs` (default 5000) is the wait between a write and its confirming read; `timeoutMs` (default 3000) is how long a read waits for the indication. Omit `configRead` and no field can be read back |
| `start`          | no       | `{uuid, type}`: the session Start command (seconds from now). Omit it and sessions can't be started |
| `neighborUpdate` | no       | `{uuid}`: Neighbor Update notifications (fixed format, decoded in code) |
| `notes`          | no       | Free text, ignored. Allowed on every object |

Each entry in `config`:

| Key             | Required | Meaning |
|-----------------|----------|---------|
| `key`           | yes      | Stable identifier (`bandwidth`) |
| `label`         | yes      | Shown in the UI and the log |
| `readId`        | yes      | Id written to Config Read for this field; must fit `configRead.type` |
| `uuid`          | yes      | The field's characteristic: written to, and indicates the value back |
| `type`          | yes      | `uint8` `uint16` `uint32` `uint64` `int8` `int16` `int32` `int64` `float32` `float64` `string` |
| `unit`          | no       | Shown in the label and display; also accepted as a suffix when typing (`-30 dBm`) |
| `siPrefixes`    | no       | Numbers only: accept and show k / M / G (`2.412G`, `20 MHz`). Works on integer types too |
| `min`, `max`    | no       | Numbers only: inclusive bounds checked before writing |
| `maxBytes`      | no       | Strings only: firmware buffer size, terminator included (default 512). Writes are further capped at 512 bytes |
| `nulTerminated` | no       | Strings only (default `true`): append a NUL on write, and on read collect indications until the NUL |
| `readBackDelayMs` | no     | Overrides `configRead.readBackDelayMs` for this field, e.g. `0` for a setting the peripheral stores itself |

Integer types are range-checked from their width (uint64 tops out at 2⁶³−1,
Dart's int limit). The Session tab uses the field keyed `duration` (seconds),
if there is one, to estimate when a live session ends.

Parsing is strict. Unknown keys (typos), duplicate keys, readIds or UUIDs, and
options that don't fit the field's type are all errors. If the file doesn't
parse, the app opens on an error screen naming the JSON path, e.g.
`spec.config[2].type: unknown type "float65"`.

## Session control plane

Start is a control-plane command: writing it **requests** a session. The
device's signalling, not the phone, decides when the session is live and when
it ends.

```
          Start written            device: live           device: ended
  idle ───────────────▶ requested ─────────────▶ live ───────────────▶ ended
   ▲                       │                                             │
   └──── Clear (local) ────┴─────────────── Start again ◀────────────────┘
```

- The app won't send Start while a session is requested or live.
- Live / ended signals are accepted from any state, since the device is the
  source of truth (e.g. a session another client started).
- **Clear** forgets the session locally and sends nothing.

The live/ended signalling isn't defined in the spec yet, so nothing drives
those transitions and a session stays at *Start sent* until it is. When the
driver/radio docs land, decode the signal in `AresClient` and call
`session.markLive(...)` / `session.markEnded(...)`. The state machine is in
`lib/ble/ares_session.dart` and the UI already reflects every state.

## Using the app

Connect from the scan screen, which filters on the Ares service UUID by
default. The status card shows MTU, what the firmware supports and any
missing or misdeclared characteristics.

- **Configure** tab: one field per spec entry, filled in from the device on
  connect. Edit a field and tap ↑ to write it, or **Write all**. Each write is
  read back after its delay (the field shows when), and a different value is
  flagged as possibly clamped. Turn off **Read back after write** to send
  writes alone, so anything the device indicates afterwards
  (such as a clamped value) shows up in the log on its own. Fields with
  `siPrefixes` accept `2.412G`, `20M`, `915.5 MHz`, `2412000000` or `1e9`.
- **Session** tab: neighbor readiness (check it before starting), then the
  session card with its state, timeline and **Start session**.
- **Log** tab: every packet in both directions, with a hex preview and, where
  the app could decode it, a summary such as `Bandwidth = 20 MHz` or
  `Description partial, 244 B so far`. Config indications also say whether a
  Config Read was pending (`while Config Read pending` / `unasked`) and how
  long after the field's last write they arrived. **Copy** puts the whole log,
  with full hex, on the clipboard.

## Code layout

- `assets/ares_spec.json`: the GATT layout and configuration fields
- `lib/ble/ares_spec.dart`: spec model, loader and validating parser
- `lib/ble/ares_config.dart`: pure-Dart wire codec driven by the spec. Covers
  every value type, NUL-terminated string reassembly (`AresConfigAssembler`),
  Config Read, Start, Neighbor Update, and user-input parsing and SI
  formatting
- `lib/ble/ares_session.dart`: session state machine (pure Dart)
- `lib/ble/ares_client.dart`: connect, discover, subscribe, and the queued
  read / write / start operations
- `lib/ble/ares_packet_log.dart`: bidirectional packet log
- `lib/ui/device_screen.dart`: connected-device screen (status card + tabs)
- `lib/ui/config_panel.dart`: Configure tab
- `lib/ui/session_panel.dart`: Session tab
- `lib/main.dart`: app and scan screen

## Dev environment

Example toolchain (WSL):

- Flutter 3.44.x (stable) at `~/development/flutter`
- Android SDK (platform 36, build-tools 36.0.0, platform-tools) at `~/Android/Sdk`
- OpenJDK 21; `PATH`/`ANDROID_HOME` exported in `~/.bashrc`

Common commands

```bash
flutter analyze
flutter test
flutter build apk --debug
```

## Notes

- `flutter_blue_plus` 2.x requires a license declaration on `connect()`; we use
  `License.nonprofit` (research use). Switch to `License.commercial` if this is ever
  distributed commercially.
- Android manifest declares `BLUETOOTH_SCAN` (neverForLocation) / `BLUETOOTH_CONNECT`
  plus legacy (≤ Android 11) permissions; iOS `Info.plist` has
  `NSBluetoothAlwaysUsageDescription`.
