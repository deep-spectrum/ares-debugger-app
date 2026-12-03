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

  /// Local time of day, `HH:MM:SS.mmm`.
  String get time => timestamp.toIso8601String().substring(11, 23);

  String get arrow => direction == PacketDirection.tx ? '→' : '←';

  /// Every byte, space-separated hex.
  String get hex => _hex(data);

  String get hexPreview {
    const max = 24;
    return data.length > max ? '${_hex(data.take(max))} …' : hex;
  }

  /// One line of a copied log: nothing truncated. Line breaks in the note
  /// (a multi-line Description, say) are escaped so each packet stays on
  /// one line; backslashes first, so `\n` in the text stays distinguishable.
  String toLogLine() => [
    '$time $arrow $characteristic (${data.length} B)',
    hex,
    ?note
        ?.replaceAll(r'\', r'\\')
        .replaceAll('\r', r'\r')
        .replaceAll('\n', r'\n'),
  ].join(' | ');

  static String _hex(Iterable<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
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

  /// The whole log as text, oldest first, for copying off the phone.
  String toText() => packets.map((p) => p.toLogLine()).join('\n');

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
