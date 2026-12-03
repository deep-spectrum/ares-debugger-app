import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ares_debugger/ble/ares_spec.dart';

String uuid(String s) => 'f2765f$s-d570-48cf-a6b7-985ff6af492c';

/// Smallest valid spec; each error test breaks one thing in a fresh copy.
Map<String, dynamic> minimal() => {
  'service': uuid('1d'),
  'configRead': <String, dynamic>{'uuid': uuid('23'), 'type': 'uint32'},
  'config': <Map<String, dynamic>>[
    {
      'key': 'bandwidth',
      'label': 'Bandwidth',
      'readId': 0,
      'uuid': uuid('1e'),
      'type': 'float64',
    },
  ],
  'start': <String, dynamic>{'uuid': uuid('25'), 'type': 'uint32'},
  'neighborUpdate': <String, dynamic>{'uuid': uuid('26')},
};

Map<String, dynamic> firstField(Map<String, dynamic> spec) =>
    (spec['config'] as List).first as Map<String, dynamic>;

void expectSpecError(Map<String, dynamic> json, String messagePart) {
  expect(
    () => AresSpec.parse(jsonEncode(json)),
    throwsA(
      isA<FormatException>().having(
        (e) => e.message,
        'message',
        contains(messagePart),
      ),
    ),
  );
}

void main() {
  group('bundled spec', () {
    // Deliberately light: the asset is meant to be edited, so this only
    // checks that it parses, not what it contains.
    test('assets/ares_spec.json parses', () {
      final spec = AresSpec.parse(File(aresSpecAsset).readAsStringSync());
      expect(spec.config, isNotEmpty);
      expect(spec.knownCharUuids, contains(spec.config.first.uuid));
    });

    test('is listed in pubspec.yaml so it gets bundled', () {
      expect(
        File('pubspec.yaml').readAsStringSync(),
        contains('- $aresSpecAsset'),
      );
    });
  });

  group('parsing', () {
    test('defaults', () {
      final spec = AresSpec.parse(jsonEncode(minimal()));
      final f = spec.config.single;
      expect(spec.byteOrder, Endian.little);
      expect(f.unit, '');
      expect(f.siPrefixes, isFalse);
      expect(f.min, isNull);
      expect(f.byteOrder, Endian.little);
      expect(spec.configRead!.readBackDelay, const Duration(seconds: 5));
      expect(spec.configRead!.timeout, const Duration(seconds: 3));
      expect(f.readBackDelay, const Duration(seconds: 5));
    });

    test('read-back delay: field overrides configRead', () {
      final json = minimal();
      (json['configRead'] as Map)
        ..['readBackDelayMs'] = 2000
        ..['timeoutMs'] = 8000;
      (json['config'] as List).add({
        'key': 'description',
        'label': 'Description',
        'readId': 4,
        'uuid': uuid('22'),
        'type': 'string',
        'readBackDelayMs': 0,
      });
      final spec = AresSpec.parse(jsonEncode(json));
      expect(spec.configRead!.timeout, const Duration(seconds: 8));
      expect(
        spec.field('bandwidth')!.readBackDelay,
        const Duration(seconds: 2),
      );
      expect(spec.field('description')!.readBackDelay, Duration.zero);
    });

    test('string defaults and write limits', () {
      String limits(Map<String, dynamic> extra) {
        final json = minimal();
        json['config'] = [
          {
            'key': 's',
            'label': 'S',
            'readId': 0,
            'uuid': uuid('1e'),
            'type': 'string',
            ...extra,
          },
        ];
        final f = AresSpec.parse(jsonEncode(json)).config.single;
        return '${f.maxBytes}/${f.nulTerminated}/${f.maxWriteTextBytes}';
      }

      expect(limits({}), '512/true/511');
      expect(limits({'maxBytes': 1024}), '1024/true/511');
      expect(limits({'maxBytes': 100}), '100/true/99');
      expect(limits({'maxBytes': 16, 'nulTerminated': false}), '16/false/16');
    });

    test('UUIDs are normalised to lowercase', () {
      final json = minimal();
      firstField(json)['uuid'] = uuid('1E').toUpperCase();
      expect(AresSpec.parse(jsonEncode(json)).config.single.uuid, uuid('1e'));
    });

    test('configRead, start and neighborUpdate are optional', () {
      final json = minimal()
        ..remove('configRead')
        ..remove('start')
        ..remove('neighborUpdate');
      final spec = AresSpec.parse(jsonEncode(json));
      expect(spec.configRead, isNull);
      expect(spec.start, isNull);
      expect(spec.neighborUpdateUuid, isNull);
      expect(spec.knownCharUuids, {uuid('1e')});
    });

    test('big-endian applies to fields and commands', () {
      final spec = AresSpec.parse(jsonEncode(minimal()..['byteOrder'] = 'big'));
      expect(spec.config.single.byteOrder, Endian.big);
      expect(spec.start!.byteOrder, Endian.big);
    });
  });

  group('errors name the JSON path', () {
    test('not JSON / not an object', () {
      expect(
        () => AresSpec.parse('{"service": '),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('not valid JSON'),
          ),
        ),
      );
      expect(() => AresSpec.parse('[]'), throwsFormatException);
    });

    test('unknown keys catch typos', () {
      expectSpecError(
        minimal()..['servcie'] = 'x',
        'spec.servcie: unknown key',
      );
      final json = minimal();
      firstField(json)['unti'] = 'Hz';
      expectSpecError(json, 'spec.config[0].unti: unknown key');
    });

    test('missing and mistyped values', () {
      var json = minimal();
      firstField(json).remove('label');
      expectSpecError(json, 'spec.config[0].label: is required');

      json = minimal();
      firstField(json)['readId'] = '0';
      expectSpecError(json, 'spec.config[0].readId: must be a whole number');

      expectSpecError(minimal()..['config'] = [], 'needs at least one field');
    });

    test('unknown type lists the valid ones', () {
      final json = minimal();
      firstField(json)['type'] = 'float65';
      expectSpecError(json, 'spec.config[0].type: unknown type "float65"');
    });

    test('bad UUID and key', () {
      var json = minimal();
      firstField(json)['uuid'] = 'f2765f1e';
      expectSpecError(json, 'not a full 128-bit UUID');

      json = minimal();
      firstField(json)['key'] = '2fast';
      expectSpecError(json, 'spec.config[0].key');
    });

    test('duplicates across fields and commands', () {
      Map<String, dynamic> withSecond(Map<String, dynamic> second) {
        final json = minimal();
        (json['config'] as List).add({
          'key': 'other',
          'label': 'Other',
          'readId': 1,
          'uuid': uuid('1f'),
          'type': 'uint32',
          ...second,
        });
        return json;
      }

      expectSpecError(withSecond({'key': 'bandwidth'}), 'share key');
      expectSpecError(withSecond({'readId': 0}), 'share readId 0');
      expectSpecError(withSecond({'uuid': uuid('1e')}), 'share uuid');
      expectSpecError(
        withSecond({'uuid': uuid('25')}),
        'start and other share uuid',
      );
    });

    test('readId must fit configRead.type', () {
      final json = minimal();
      (json['configRead'] as Map)['type'] = 'uint8';
      firstField(json)['readId'] = 300;
      expectSpecError(json, 'does not fit configRead.type uint8');
    });

    test('options that do not apply to the type', () {
      var json = minimal();
      firstField(json)
        ..['type'] = 'string'
        ..['siPrefixes'] = true;
      expectSpecError(json, 'only applies to numeric fields');

      json = minimal();
      firstField(json)['maxBytes'] = 8;
      expectSpecError(json, 'only applies to string fields');

      json = minimal();
      firstField(json)
        ..['min'] = 10
        ..['max'] = 5;
      expectSpecError(json, 'min 10 is greater than max 5');
    });

    test('timings are whole, non-negative milliseconds', () {
      var json = minimal();
      (json['configRead'] as Map)['readBackDelayMs'] = -1;
      expectSpecError(
        json,
        'spec.configRead.readBackDelayMs: must be at least 0 ms',
      );

      json = minimal();
      (json['configRead'] as Map)['timeoutMs'] = 0;
      expectSpecError(json, 'spec.configRead.timeoutMs: must be at least 1 ms');

      json = minimal();
      firstField(json)['readBackDelayMs'] = 2.5;
      expectSpecError(
        json,
        'spec.config[0].readBackDelayMs: must be a whole number',
      );

      // Timing belongs to Config Read, not Start.
      json = minimal();
      (json['start'] as Map)['timeoutMs'] = 100;
      expectSpecError(json, 'spec.start.timeoutMs: unknown key');

      // Without Config Read nothing is read back, so a delay is a mistake.
      json = minimal()..remove('configRead');
      firstField(json)['readBackDelayMs'] = 1000;
      expectSpecError(json, 'spec.config[0].readBackDelayMs: needs configRead');
    });

    test('commands must be integer types', () {
      final json = minimal();
      (json['start'] as Map)['type'] = 'float32';
      expectSpecError(json, 'spec.start.type: must be an integer type');
    });

    test('byteOrder must be little or big', () {
      expectSpecError(minimal()..['byteOrder'] = 'middle', 'spec.byteOrder');
    });
  });
}
