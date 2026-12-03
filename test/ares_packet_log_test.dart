import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ares_debugger/ble/ares_packet_log.dart';

void main() {
  test('copied log is oldest first, untruncated, with notes', () {
    final log = AresPacketLog()
      ..tx(
        'Config Read',
        Uint8List.fromList([4, 0]),
        note: 'request Description',
      )
      ..rx('Bandwidth', Uint8List.fromList(List.generate(30, (i) => i)));

    final lines = log.toText().split('\n');
    expect(lines, hasLength(2));
    expect(
      lines[0],
      matches(
        RegExp(
          r'^\d\d:\d\d:\d\d\.\d{3} → Config Read \(2 B\) \| 04 00 \| '
          r'request Description$',
        ),
      ),
    );
    // On screen the hex is cut at 24 bytes; the copy keeps all 30.
    expect(log.packets[1].hexPreview, endsWith('…'));
    expect(lines[1], contains('← Bandwidth (30 B) | 00 01 02'));
    expect(lines[1], endsWith('1c 1d'));
  });

  test('a multi-line note stays on one line', () {
    final log = AresPacketLog()
      ..tx(
        'Description',
        Uint8List.fromList([0x61]),
        note: 'line one\nline two',
      );
    expect(log.toText(), endsWith(r'| line one\nline two'));
    expect(log.toText().split('\n'), hasLength(1));
  });

  test('a literal backslash-n is not mistaken for a line break', () {
    final log = AresPacketLog()
      ..tx('Description', Uint8List.fromList([0x61]), note: r'C:\new');
    expect(log.toText(), endsWith(r'| C:\\new'));
  });
}
