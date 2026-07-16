# Ares Debugger

Flutter app (Android / iOS) for debugging low-level BLE packets from **Ares** devices,
built on [flutter_blue_plus](https://pub.dev/packages/flutter_blue_plus).

First use case: on connect, receive an image file streamed over indications and display it.

## Ares GATT protocol

| Handle | Attribute                   | UUID                                   | Properties |
|--------|-----------------------------|----------------------------------------|------------|
| 0x0001 | Ares Service                | `f2765f1d-d570-48cf-a6b7-985ff6af492c` | —          |
| 0x0003 | Chunks Characteristic Value | `f2765f1e-d570-48cf-a6b7-985ff6af492c` | Indicate   |
| 0x0006 | Image Characteristic Value  | `f2765f1f-d570-48cf-a6b7-985ff6af492c` | Indicate   |

Both characteristics have CCCDs (0x2902) set to `0x02` (indications).

### Current protocol assumptions (adjust in `lib/ble/ares_image_transfer.dart`)

- **Chunks** indicates control metadata: first 4 bytes = total chunk count (uint32, little-endian).
  A new count announcement resets/starts a transfer.
- **Image** indicates raw image payload, one chunk per indication, concatenated in arrival order.
- Transfer completes when the announced count is reached, or after 1.5 s of inactivity
  (fallback when no count was announced).

Every indication is logged raw (timestamp, characteristic, length, hex) in the on-screen
packet log, so actual firmware behavior can be inspected and the assumptions corrected.

## Code layout

- `lib/ble/ares_protocol.dart` — service/characteristic UUIDs
- `lib/ble/ares_image_transfer.dart` — packet log + image reassembly state machine (unit-tested)
- `lib/ble/ares_client.dart` — connect, service discovery, subscribe to indications (MTU 512 requested)
- `lib/main.dart` — scan screen (filters on Ares service UUID by default) + device screen
  (status, transfer progress, image preview, packet log)

## Dev environment

Example toolchain:

- Flutter 3.44.6 (stable) at `~/development/flutter`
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
