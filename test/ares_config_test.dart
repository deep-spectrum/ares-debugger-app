import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ares_debugger/ble/ares_config.dart';
import 'package:ares_debugger/ble/ares_spec.dart';

Uint8List u8(List<int> bytes) => Uint8List.fromList(bytes);

String uuid(String s) => 'f2765f$s-d570-48cf-a6b7-985ff6af492c';

Map<String, dynamic> field(
  String key,
  int readId,
  String uuidSuffix,
  String type, [
  Map<String, dynamic> extra = const {},
]) => {
  'key': key,
  'label': key[0].toUpperCase() + key.substring(1),
  'readId': readId,
  'uuid': uuid(uuidSuffix),
  'type': type,
  ...extra,
};

/// A spec independent of assets/ares_spec.json (so editing the real spec
/// doesn't break codec tests), with one field per interesting type.
AresSpec testSpec({String byteOrder = 'little'}) => AresSpec.parse(
  jsonEncode({
    'byteOrder': byteOrder,
    'service': uuid('1d'),
    'configRead': {'uuid': uuid('23'), 'type': 'uint32'},
    'config': [
      field('bandwidth', 0, '1e', 'float64', {
        'unit': 'Hz',
        'siPrefixes': true,
      }),
      field('referenceLevel', 2, '20', 'float64', {'unit': 'dBm'}),
      field('duration', 3, '21', 'uint32', {'unit': 's'}),
      field('description', 4, '22', 'string', {'maxBytes': 1024}),
      field('gain', 10, '30', 'int8', {'unit': 'dB', 'min': -20, 'max': 20}),
      field('channel', 11, '31', 'uint16'),
      field('offset', 12, '32', 'int32'),
      field('scale', 13, '33', 'float32'),
      field('counter', 14, '34', 'uint64'),
      field('tag', 15, '35', 'string', {
        'maxBytes': 16,
        'nulTerminated': false,
      }),
      field('rate', 16, '36', 'uint32', {'unit': 'Hz', 'siPrefixes': true}),
    ],
    'start': {'uuid': uuid('25'), 'type': 'uint32'},
    'neighborUpdate': {'uuid': uuid('26')},
  }),
);

// Hand-checked IEEE-754 little-endian encodings.
const twentyMHz = [0x00, 0x00, 0x00, 0x00, 0xd0, 0x12, 0x73, 0x41]; // 2e7
const minus30 = [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3e, 0xc0]; // -30.0

/// Splits [bytes] into indications of at most [size] bytes, as firmware
/// would when a value exceeds MTU − 3.
List<Uint8List> chunks(List<int> bytes, int size) => [
  for (var i = 0; i < bytes.length; i += size)
    u8(bytes.sublist(i, (i + size).clamp(0, bytes.length))),
];

Matcher formatError(Object messageMatcher) => throwsA(
  isA<FormatException>().having((e) => e.message, 'message', messageMatcher),
);

void main() {
  final spec = testSpec();
  AresFieldSpec f(String key) => spec.field(key)!;
  AresConfigValue v(String key, Object value) => AresConfigValue(f(key), value);
  AresConfigValue parse(String key, String text) =>
      AresConfigValue.parse(f(key), text);

  group('encode', () {
    test('float64 values are little-endian IEEE-754', () {
      expect(v('bandwidth', 20e6).encode(), u8(twentyMHz));
      expect(v('referenceLevel', -30.0).encode(), u8(minus30));
    });

    test('integers of every width and signedness', () {
      expect(v('duration', 60).encode(), u8([60, 0, 0, 0]));
      expect(v('duration', 0xffffffff).encode(), u8([0xff, 0xff, 0xff, 0xff]));
      expect(v('gain', -5).encode(), u8([0xfb]));
      expect(v('channel', 0x0102).encode(), u8([0x02, 0x01]));
      expect(v('offset', -2).encode(), u8([0xfe, 0xff, 0xff, 0xff]));
      expect(v('counter', 1 << 40).encode(), u8([0, 0, 0, 0, 0, 1, 0, 0]));
    });

    test('float32', () {
      expect(v('scale', 1.5).encode(), u8([0x00, 0x00, 0xc0, 0x3f]));
    });

    test('NUL-terminated string gets its terminator', () {
      expect(
        v('description', 'héllo').encode(),
        u8([0x68, 0xc3, 0xa9, 0x6c, 0x6c, 0x6f, 0x00]),
      );
      expect(v('description', '').encode(), u8([0x00]));
    });

    test('non-terminated string is bare UTF-8', () {
      expect(v('tag', 'ab').encode(), u8([0x61, 0x62]));
    });

    test('big-endian spec flips multi-byte fields', () {
      final be = testSpec(byteOrder: 'big');
      expect(
        AresConfigValue(be.field('channel')!, 0x0102).encode(),
        u8([0x01, 0x02]),
      );
      expect(
        AresConfigValue(be.field('bandwidth')!, 20e6).encode(),
        u8(twentyMHz.reversed.toList()),
      );
      expect(encodeStart(be.start!, 5), u8([0, 0, 0, 5]));
    });

    test('Config Read request is the readId in configRead.type', () {
      expect(
        encodeConfigReadRequest(spec.configRead!, f('bandwidth')),
        u8([0, 0, 0, 0]),
      );
      expect(
        encodeConfigReadRequest(spec.configRead!, f('description')),
        u8([4, 0, 0, 0]),
      );
      // Spreadsheet rev 2 narrowed Config Read to uint16.
      const narrow = AresCommandSpec(
        uuid: '',
        type: AresValueType.uint16,
        byteOrder: Endian.little,
      );
      expect(encodeConfigReadRequest(narrow, f('description')), u8([4, 0]));
    });

    test('Start is seconds in start.type', () {
      expect(encodeStart(spec.start!, 5), u8([5, 0, 0, 0]));
      expect(encodeStart(spec.start!, 0x01020304), u8([4, 3, 2, 1]));
      expect(() => encodeStart(spec.start!, -1), throwsArgumentError);
      expect(() => encodeStart(spec.start!, 0x100000000), throwsArgumentError);
    });
  });

  group('decode', () {
    test('rejects numbers of the wrong length with a useful message', () {
      expect(
        () => AresConfigValue.decode(f('bandwidth'), u8([1, 2, 3])),
        formatError('Bandwidth: expected 8-byte float64, got 3 B'),
      );
      expect(
        () => AresConfigValue.decode(f('channel'), u8([1])),
        formatError(contains('expected 2-byte uint16, got 1 B')),
      );
    });

    test('signed and unsigned integers', () {
      expect(AresConfigValue.decode(f('gain'), u8([0xfb])).value, -5);
      expect(AresConfigValue.decode(f('channel'), u8([2, 1])).value, 0x0102);
      expect(
        AresConfigValue.decode(f('offset'), u8([0xfe, 0xff, 0xff, 0xff])).value,
        -2,
      );
    });

    test('uint64 beyond 2⁶³−1 is reported, not wrapped negative', () {
      expect(
        () => AresConfigValue.decode(
          f('counter'),
          u8([0, 0, 0, 0, 0, 0, 0, 0x80]),
        ),
        formatError(contains('exceeds')),
      );
    });

    test('non-terminated string is taken whole', () {
      expect(
        AresConfigValue.decode(f('tag'), u8([0x61, 0, 0x62])).value,
        'a\u0000b',
      );
    });
  });

  group('AresConfigAssembler', () {
    late AresConfigAssembler a;
    setUp(() => a = AresConfigAssembler());

    test('numbers are complete in one indication', () {
      expect(a.add(f('bandwidth'), u8(twentyMHz)), v('bandwidth', 20e6));
      expect(
        a.add(f('referenceLevel'), u8(minus30)),
        v('referenceLevel', -30.0),
      );
      expect(a.add(f('duration'), u8([60, 0, 0, 0])), v('duration', 60));
    });

    test('description in one NUL-terminated indication', () {
      expect(
        a.add(f('description'), u8([0x61, 0x62, 0x00])),
        v('description', 'ab'),
      );
      expect(a.pendingBytes(f('description')), 0);
    });

    test('a lone NUL is the empty string', () {
      expect(a.add(f('description'), u8([0x00])), v('description', ''));
    });

    test('split across indications, mid UTF-8 character', () {
      // "aé b" = 61 c3 a9 20 62; split between c3 and a9.
      expect(a.add(f('description'), u8([0x61, 0xc3])), isNull);
      expect(a.pendingBytes(f('description')), 2);
      expect(a.add(f('description'), u8([0xa9, 0x20])), isNull);
      expect(
        a.add(f('description'), u8([0x62, 0x00])),
        v('description', 'aé b'),
      );
      expect(a.pendingBytes(f('description')), 0);
    });

    test('terminator alone in the last indication', () {
      expect(a.add(f('description'), u8([0x61, 0x62])), isNull);
      expect(a.add(f('description'), u8([0x00])), v('description', 'ab'));
    });

    test('bytes after the NUL are ignored', () {
      expect(
        a.add(f('description'), u8([0x61, 0x00, 0x7a, 0x7a, 0x00])),
        v('description', 'a'),
      );
      expect(a.pendingBytes(f('description')), 0);
    });

    test('other fields do not disturb a pending string', () {
      expect(a.add(f('description'), u8([0x61])), isNull);
      a.add(f('duration'), u8([1, 0, 0, 0]));
      a.add(f('tag'), u8([0x7a]));
      expect(a.add(f('description'), u8([0x62, 0x00])), v('description', 'ab'));
    });

    test('reset drops a partial string', () {
      expect(a.add(f('description'), u8([0x78, 0x78])), isNull);
      a.reset(f('description'));
      expect(a.pendingBytes(f('description')), 0);
      expect(a.add(f('description'), u8([0x61, 0x00])), v('description', 'a'));
    });

    test('overflowing maxBytes without a NUL is rejected and cleared', () {
      final big = List.filled(1024, 0x61);
      expect(a.add(f('description'), u8(big)), isNull);
      expect(
        () => a.add(f('description'), u8([0x61])),
        formatError(contains('without a NUL terminator')),
      );
      expect(a.pendingBytes(f('description')), 0);
      expect(a.add(f('description'), u8([0x62, 0x00])), v('description', 'b'));
    });
  });

  group('parse / round trip', () {
    test('every field survives parse → encode → indications → value', () {
      const inputs = {
        'bandwidth': '20000000',
        'referenceLevel': '-30.5',
        'duration': '3600',
        'description': 'roof test, 3 nodes — ünïcode',
        'gain': '-7',
        'channel': '65535',
        'offset': '-2147483648',
        'scale': '0.1',
        'counter': '9223372036854775807',
        'tag': 'node-7',
        'rate': '20M',
      };
      expect(inputs.keys, unorderedEquals(spec.config.map((f) => f.key)));
      for (final MapEntry(:key, value: text) in inputs.entries) {
        final field = f(key);
        final value = AresConfigValue.parse(field, text);
        final encoded = value.encode();
        expect(AresConfigValue.decode(field, encoded), value, reason: key);
        // Through the assembler; NUL-terminated strings in 5-byte pieces.
        final a = AresConfigAssembler();
        final pieces = field.type.isString && field.nulTerminated
            ? chunks(encoded, 5)
            : [encoded];
        AresConfigValue? got;
        for (final p in pieces) {
          got = a.add(field, p);
        }
        expect(got, value, reason: key);
      }
    });

    test('a max-length description round-trips through the assembler', () {
      final text = 'x' * f('description').maxWriteTextBytes;
      final value = parse('description', text);
      final encoded = value.encode();
      expect(encoded.length, maxAttributeBytes);
      final a = AresConfigAssembler();
      AresConfigValue? got;
      for (final p in chunks(encoded, 244)) {
        got = a.add(f('description'), p);
      }
      expect(got, value);
    });

    test('SI prefixes, unit suffix and separators', () {
      double bw(String s) => parse('bandwidth', s).value as double;
      expect(bw('2412000000'), 2412000000);
      expect(bw('2.412G'), 2.412e9);
      expect(bw('2412 MHz'), 2.412e9);
      expect(bw('915.5m'), 915.5e6);
      expect(bw('20k'), 20e3);
      expect(bw('1e9'), 1e9);
      expect(bw('2,412,000,000 Hz'), 2.412e9);
    });

    test('SI prefixes on an integer field must land on a whole number', () {
      expect(parse('rate', '20M').value, 20000000);
      expect(parse('rate', '1.5k').value, 1500);
      expect(() => parse('rate', '1.0005k'), formatError(contains('whole')));
      expect(
        () => parse('rate', '5G'),
        formatError(contains('0 to 4294967295')),
      );
    });

    test('a trailing unit is accepted on any numeric field', () {
      expect(parse('referenceLevel', '-30 dBm').value, -30.0);
      expect(parse('duration', '60 s').value, 60);
      expect(parse('duration', '60s').value, 60);
    });

    test('integer ranges come from the type', () {
      expect(
        () => parse('channel', '65536'),
        formatError('Channel: must be a whole number from 0 to 65535'),
      );
      expect(
        () => parse('offset', '2147483648'),
        formatError(contains('-2147483648 to 2147483647')),
      );
      expect(() => parse('duration', '-1'), throwsFormatException);
      expect(() => parse('duration', '4294967296'), throwsFormatException);
      expect(() => parse('duration', '1.5'), throwsFormatException);
      expect(() => parse('counter', '-1'), throwsFormatException);
    });

    test('min / max from the spec', () {
      expect(parse('gain', '20').value, 20);
      expect(
        () => parse('gain', '21'),
        formatError('Gain: must be at most 20'),
      );
      expect(
        () => parse('gain', '-21'),
        formatError('Gain: must be at least -20'),
      );
    });

    test('float32 range', () {
      expect(() => parse('scale', '1e39'), formatError(contains('float32')));
    });

    test('rejects nonsense with the field name in the message', () {
      expect(
        () => parse('bandwidth', 'abc'),
        formatError(startsWith('Bandwidth:')),
      );
      expect(() => parse('bandwidth', ''), throwsFormatException);
      expect(() => parse('duration', 'sixty'), throwsFormatException);
    });

    test('string length limits, counted in UTF-8 bytes', () {
      final desc = f('description');
      expect(desc.maxWriteTextBytes, 511); // 512-byte write incl. NUL
      expect(parse('description', 'x' * 511).value, 'x' * 511);
      expect(() => parse('description', 'x' * 512), throwsFormatException);
      expect(() => parse('description', 'é' * 256), throwsFormatException);

      final tag = f('tag');
      expect(tag.maxWriteTextBytes, 16); // no NUL, buffer 16
      expect(parse('tag', 'x' * 16).value, 'x' * 16);
      expect(() => parse('tag', 'x' * 17), throwsFormatException);
    });

    test('NUL-terminated strings may not contain NUL', () {
      expect(
        () => parse('description', 'a\u0000b'),
        formatError(contains('NUL')),
      );
    });
  });

  group('display', () {
    test('formatSi picks a sensible prefix', () {
      expect(formatSi(2412000000, 'Hz'), '2.412 GHz');
      expect(formatSi(20e6, 'Hz'), '20 MHz');
      expect(formatSi(915.5e6, 'Hz'), '915.5 MHz');
      expect(formatSi(1e3, 'Hz'), '1 kHz');
      expect(formatSi(500, 'Hz'), '500 Hz');
      expect(formatSi(20000000, ''), '20M');
    });

    test('display and edit strings', () {
      expect(v('bandwidth', 2412000000.0).toEditString(), '2412000000');
      expect(v('bandwidth', 2412000000.0).toDisplayString(), '2.412 GHz');
      expect(v('referenceLevel', -30.5).toEditString(), '-30.5');
      expect(v('referenceLevel', -30.5).toDisplayString(), '-30.5 dBm');
      expect(v('duration', 60).toDisplayString(), '60 s');
      expect(v('channel', 7).toDisplayString(), '7');
      expect(v('rate', 20000000).toDisplayString(), '20 MHz');
      expect(v('description', '').toDisplayString(), '(empty)');
      expect(v('tag', 'n7').toDisplayString(), '"n7"');
    });

    test('float32 read back shows what was typed and compares equal', () {
      final typed = parse('scale', '0.1');
      final back = AresConfigValue.decode(f('scale'), typed.encode());
      expect(back.value, isNot(0.1)); // widened float32 noise
      expect(back.toEditString(), '0.1');
      expect(back, typed);
    });
  });

  group('decodeNeighborUpdate', () {
    test('decodes the repeated block', () {
      final n = decodeNeighborUpdate(u8([2, 0x01, 0x00, 1, 0x02, 0x01, 0]));
      expect(n.neighbors, [
        const AresNeighbor(id: 1, readyFlag: 1),
        const AresNeighbor(id: 0x0102, readyFlag: 0),
      ]);
      expect(n.readyCount, 1);
      expect(n.allReady, isFalse);
      expect(n.trailingBytes, 0);
    });

    test('honours the spec byte order for ids', () {
      final n = decodeNeighborUpdate(
        u8([1, 0x01, 0x02, 1]),
        byteOrder: Endian.big,
      );
      expect(n.neighbors.single.id, 0x0102);
    });

    test('zero neighbors is valid and not "all ready"', () {
      final n = decodeNeighborUpdate(u8([0]));
      expect(n.neighbors, isEmpty);
      expect(n.allReady, isFalse);
    });

    test('all ready when every flag is exactly 1', () {
      expect(decodeNeighborUpdate(u8([2, 5, 0, 1, 6, 0, 1])).allReady, isTrue);
      // Anything other than 1 is "not ready" but the raw flag is kept.
      final odd = decodeNeighborUpdate(u8([1, 5, 0, 2]));
      expect(odd.allReady, isFalse);
      expect(odd.neighbors.single.readyFlag, 2);
    });

    test('rejects empty or truncated payloads', () {
      expect(() => decodeNeighborUpdate(u8([])), throwsFormatException);
      expect(
        () => decodeNeighborUpdate(u8([2, 1, 0, 1])),
        formatError(contains('claims 2 neighbors (7 B) but is only 4 B')),
      );
    });

    test('reports unexpected trailing bytes instead of failing', () {
      final n = decodeNeighborUpdate(u8([1, 5, 0, 1, 99, 99]));
      expect(n.neighbors.single.id, 5);
      expect(n.trailingBytes, 2);
    });
  });
}
