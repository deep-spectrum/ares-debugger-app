import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'ares_protocol.dart';

/// A single raw packet received over one of the Ares characteristics,
/// kept for the on-screen packet log.
class AresPacket {
  AresPacket({
    required this.timestamp,
    required this.characteristic,
    required this.data,
  });

  final DateTime timestamp;
  final String characteristic;
  final Uint8List data;

  String get hexPreview {
    const max = 24;
    final shown = data
        .take(max)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join(' ');
    return data.length > max ? '$shown …' : shown;
  }
}

enum TransferState { idle, receiving, complete }

/// Reassembles an image streamed over the Ares service.
///
/// Protocol assumptions (adjust here once firmware semantics are pinned down):
/// - The `Chunks` characteristic (0x0003) indicates control metadata. The
///   first 4 bytes are read as a little-endian uint32 giving the total number
///   of chunks in the upcoming image.
/// - The `Image` characteristic (0x0006) indicates the raw image payload,
///   one chunk per indication, in order. Chunks are concatenated as-is.
/// - The transfer is considered complete when the announced chunk count has
///   been received, or — if no count was announced — after
///   [inactivityTimeout] with no further indications (fallback flush).
class AresImageTransfer extends ChangeNotifier {
  AresImageTransfer({
    this.inactivityTimeout = const Duration(milliseconds: 1500),
  });

  final Duration inactivityTimeout;

  /// Called with the reassembled bytes each time a transfer completes.
  /// Keeps side effects (e.g. saving to disk) out of this class.
  void Function(Uint8List bytes)? onImageComplete;

  /// Newest-last log of raw indications, capped at [maxLoggedPackets] so a
  /// long-running debug session doesn't grow memory without bound.
  final List<AresPacket> packets = [];
  static const int maxLoggedPackets = 1000;
  final BytesBuilder _imageBytes = BytesBuilder(copy: true);

  TransferState state = TransferState.idle;
  int? expectedChunks;
  int receivedChunks = 0;
  Uint8List? completedImage;
  Timer? _flushTimer;

  int get receivedBytes => _imageBytes.length;

  void onChunksIndication(Uint8List data) {
    _log(AresProtocol.charName(AresProtocol.chunksCharUuid), data);
    if (data.length >= 4) {
      expectedChunks = ByteData.sublistView(
        data,
        0,
        4,
      ).getUint32(0, Endian.little);
      // A new count announcement starts a fresh transfer.
      _resetImage();
      state = TransferState.receiving;
    }
    notifyListeners();
  }

  void onImageIndication(Uint8List data) {
    _log(AresProtocol.charName(AresProtocol.imageCharUuid), data);
    if (state == TransferState.complete) {
      // New data after completion: treat as the start of a new image.
      _resetImage();
    }
    state = TransferState.receiving;
    _imageBytes.add(data);
    receivedChunks++;

    if (expectedChunks != null && receivedChunks >= expectedChunks!) {
      _complete();
    } else {
      _armFlushTimer();
    }
    notifyListeners();
  }

  void _armFlushTimer() {
    _flushTimer?.cancel();
    _flushTimer = Timer(inactivityTimeout, () {
      if (state == TransferState.receiving && receivedBytes > 0) {
        _complete();
        notifyListeners();
      }
    });
  }

  void _complete() {
    _flushTimer?.cancel();
    completedImage = _imageBytes.toBytes();
    state = TransferState.complete;
    onImageComplete?.call(completedImage!);
  }

  void _resetImage() {
    _flushTimer?.cancel();
    _imageBytes.clear();
    receivedChunks = 0;
    completedImage = null;
  }

  void _log(String characteristic, Uint8List data) {
    if (packets.length >= maxLoggedPackets) {
      packets.removeAt(0);
    }
    packets.add(
      AresPacket(
        timestamp: DateTime.now(),
        characteristic: characteristic,
        data: data,
      ),
    );
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    super.dispose();
  }
}
