import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

/// Requests the runtime permissions Android needs before scanning/connecting
/// over BLE. Declaring permissions in AndroidManifest.xml is not sufficient
/// on its own — an explicit runtime grant is required.
///
/// Which permissions apply depends on the Android version:
/// - Android 12+ (API 31+): BLUETOOTH_SCAN / BLUETOOTH_CONNECT ("Nearby
///   devices"). Location is NOT needed — we scan with `neverForLocation`,
///   and the manifest only declares ACCESS_FINE_LOCATION up to API 30, so
///   requesting it here would fail with no prompt shown.
/// - Android ≤ 11 (API ≤ 30): ACCESS_FINE_LOCATION is what gates BLE scan
///   results; the legacy BLUETOOTH permissions are install-time grants.
///
/// iOS prompts automatically via NSBluetoothAlwaysUsageDescription, so this
/// is a no-op there.
Future<bool> requestBlePermissions() async {
  if (!Platform.isAndroid) return true;

  final sdkInt = (await DeviceInfoPlugin().androidInfo).version.sdkInt;

  final permissions = sdkInt >= 31
      ? [Permission.bluetoothScan, Permission.bluetoothConnect]
      : [Permission.locationWhenInUse];

  final statuses = await permissions.request();
  return statuses.values.every((s) => s.isGranted || s.isLimited);
}
