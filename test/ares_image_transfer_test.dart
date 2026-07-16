import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ares_debugger/ble/ares_image_transfer.dart';

Uint8List u8(List<int> bytes) => Uint8List.fromList(bytes);

void main() {
  test('reassembles image when chunk count is announced first', () {
    final t = AresImageTransfer();
    // Chunks characteristic announces 3 chunks (uint32 LE).
    t.onChunksIndication(u8([3, 0, 0, 0]));
    expect(t.expectedChunks, 3);
    expect(t.state, TransferState.receiving);

    t.onImageIndication(u8([1, 2]));
    t.onImageIndication(u8([3, 4]));
    expect(t.state, TransferState.receiving);
    t.onImageIndication(u8([5]));

    expect(t.state, TransferState.complete);
    expect(t.completedImage, u8([1, 2, 3, 4, 5]));
    expect(t.packets.length, 4);
  });

  test('flushes after inactivity when no count was announced', () async {
    final t = AresImageTransfer(
      inactivityTimeout: const Duration(milliseconds: 50),
    );
    t.onImageIndication(u8([9, 9]));
    t.onImageIndication(u8([8]));
    expect(t.state, TransferState.receiving);

    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(t.state, TransferState.complete);
    expect(t.completedImage, u8([9, 9, 8]));
  });

  test('packet log is capped at maxLoggedPackets', () {
    final t = AresImageTransfer();
    for (var i = 0; i < AresImageTransfer.maxLoggedPackets + 5; i++) {
      t.onImageIndication(u8([i & 0xff]));
    }
    expect(t.packets.length, AresImageTransfer.maxLoggedPackets);
    // Oldest entries were evicted: first remaining packet is packet #5.
    expect(t.packets.first.data, u8([5]));
    t.dispose();
  });

  test('new count announcement resets a completed transfer', () {
    final t = AresImageTransfer();
    t.onChunksIndication(u8([1, 0, 0, 0]));
    t.onImageIndication(u8([1]));
    expect(t.state, TransferState.complete);

    t.onChunksIndication(u8([2, 0, 0, 0]));
    expect(t.state, TransferState.receiving);
    expect(t.receivedChunks, 0);
    t.onImageIndication(u8([7]));
    t.onImageIndication(u8([8]));
    expect(t.completedImage, u8([7, 8]));
  });
}
