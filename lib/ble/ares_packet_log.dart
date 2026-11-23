import 'package:flutter/foundation.dart';

enum PacketDirection {
  /// Indication / notification received from the device.
  rx,

  /// Write sent to the device.
  tx,
}

/// A single raw packet in either direction, kept for the on-screen log.
class AresPacket {
  AresPacket({
    required this.timestamp,
    required this.direction,
    required this.characteristic,
    required this.data,
    this.note,
  });

  final DateTime timestamp;
  final PacketDirection direction;
  final String characteristic;
  final Uint8List data;

  /// Optional decoded summary (e.g. `Bandwidth = 20 MHz`, or why decoding
  /// failed). Raw bytes are always kept regardless.
  final String? note;

  String get hexPreview {
    const max = 24;
    final shown = data
        .take(max)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join(' ');
    return data.length > max ? '$shown …' : shown;
  }
}

/// Newest-last log of everything sent to / received from one device, so the
/// UI shows a single timeline. Capped at [maxLoggedPackets] so a long debug
/// session doesn't grow memory without bound.
class AresPacketLog extends ChangeNotifier {
  static const int maxLoggedPackets = 1000;

  final List<AresPacket> packets = [];

  void rx(String characteristic, Uint8List data, {String? note}) =>
      _add(PacketDirection.rx, characteristic, data, note);

  void tx(String characteristic, Uint8List data, {String? note}) =>
      _add(PacketDirection.tx, characteristic, data, note);

  void clear() {
    packets.clear();
    notifyListeners();
  }

  void _add(
    PacketDirection direction,
    String characteristic,
    Uint8List data,
    String? note,
  ) {
    if (packets.length >= maxLoggedPackets) {
      packets.removeAt(0);
    }
    packets.add(
      AresPacket(
        timestamp: DateTime.now(),
        direction: direction,
        characteristic: characteristic,
        data: data,
        note: note,
      ),
    );
    notifyListeners();
  }
}
