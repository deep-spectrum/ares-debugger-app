import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../storage/image_store.dart';
import 'ares_image_transfer.dart';
import 'ares_protocol.dart';

/// Owns the connection to one Ares device: connect, discover the Ares
/// service, enable indications on both characteristics, and feed incoming
/// packets into [transfer].
class AresClient extends ChangeNotifier {
  AresClient(this.device, {AresImageStore? store})
    : _store = store ?? AresImageStore() {
    transfer.onImageComplete = _autoSave;
  }

  final BluetoothDevice device;
  final AresImageTransfer transfer = AresImageTransfer();
  final AresImageStore _store;

  BluetoothConnectionState connectionState =
      BluetoothConnectionState.disconnected;
  String status = 'Connecting…';
  int? mtu;

  /// Filename of the most recently auto-saved image (or an error note).
  String? lastSaved;

  Future<void> _autoSave(Uint8List bytes) async {
    try {
      final file = await _store.save(bytes);
      lastSaved = file.uri.pathSegments.last;
    } catch (e) {
      lastSaved = 'save failed: $e';
    }
    notifyListeners();
  }

  final List<StreamSubscription> _subs = [];

  Future<void> connectAndListen() async {
    _subs.add(
      device.connectionState.listen((s) {
        connectionState = s;
        if (s == BluetoothConnectionState.disconnected) {
          status = 'Disconnected';
        }
        notifyListeners();
      }),
    );

    try {
      // License.nonprofit: ARENA / WiSE Lab research use. Switch to
      // License.commercial if this app is ever distributed commercially.
      await device.connect(license: License.nonprofit, mtu: 512);
      _subs.add(
        device.mtu.listen((m) {
          mtu = m;
          notifyListeners();
        }),
      );

      status = 'Discovering services…';
      notifyListeners();
      final services = await device.discoverServices();

      final ares = services.where((s) => s.uuid == AresProtocol.serviceUuid);
      if (ares.isEmpty) {
        status = 'Ares service not found on device';
        notifyListeners();
        return;
      }

      for (final c in ares.first.characteristics) {
        if (c.uuid == AresProtocol.chunksCharUuid) {
          _subs.add(
            c.onValueReceived.listen(
              (v) => transfer.onChunksIndication(Uint8List.fromList(v)),
            ),
          );
          await c.setNotifyValue(true);
        } else if (c.uuid == AresProtocol.imageCharUuid) {
          _subs.add(
            c.onValueReceived.listen(
              (v) => transfer.onImageIndication(Uint8List.fromList(v)),
            ),
          );
          await c.setNotifyValue(true);
        }
      }

      status = 'Subscribed — waiting for indications';
      notifyListeners();
    } catch (e) {
      status = 'Error: $e';
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    try {
      await device.disconnect();
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    transfer.dispose();
    super.dispose();
  }
}
