import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

/// The Ares GATT layout and configuration fields, loaded from
/// [aresSpecAsset] so fields can be added or retyped without touching code.
/// See README.md ("Spec file") for the schema.
///
/// Parsing is strict: unknown keys, duplicate ids/UUIDs and options that
/// don't apply to a field's type are errors, reported with their JSON path,
/// so a typo in a hand-edited spec fails loudly at startup.

const String aresSpecAsset = 'assets/ares_spec.json';

/// Largest attribute value a single GATT write can carry (ATT, Core spec
/// Vol 3 Part F §3.2.9; Android rejects longer writes).
const int maxAttributeBytes = 512;

/// How long after a write the app waits before reading the field back, when
/// the spec doesn't say. The device applies settings asynchronously (down
/// through the driver), so an immediate read would see the old value.
const Duration defaultReadBackDelay = Duration(milliseconds: 5000);

/// How long a Config Read waits for its indication, when the spec doesn't
/// say.
const Duration defaultConfigReadTimeout = Duration(milliseconds: 3000);

Future<AresSpec> loadBundledAresSpec() async =>
    AresSpec.parse(await rootBundle.loadString(aresSpecAsset));

/// Wire types a field (or command) can have.
enum AresValueType {
  uint8(1),
  uint16(2),
  uint32(4),
  uint64(8),
  int8(1, signed: true),
  int16(2, signed: true),
  int32(4, signed: true),
  int64(8, signed: true),
  float32(4, isFloat: true),
  float64(8, isFloat: true),
  string(null);

  const AresValueType(this.size, {this.signed = false, this.isFloat = false});

  /// Encoded size in bytes; null for [string].
  final int? size;
  final bool signed;
  final bool isFloat;

  bool get isString => size == null;
  bool get isInteger => size != null && !isFloat;

  /// Whether [v] fits this integer type. uint64 is limited to 2⁶³−1 because
  /// Dart ints are signed 64-bit.
  bool fitsInt(int v) {
    final bits = size! * 8;
    if (signed) {
      if (bits == 64) return true;
      final half = 1 << (bits - 1);
      return v >= -half && v < half;
    }
    return v >= 0 && (bits == 64 || v < (1 << bits));
  }

  /// Human-readable range of an integer type, for error messages.
  String get rangeText {
    final bits = size! * 8;
    if (signed) {
      if (bits == 64) return '−2⁶³ to 2⁶³−1';
      final half = 1 << (bits - 1);
      return '${-half} to ${half - 1}';
    }
    return bits == 64 ? '0 to 2⁶³−1' : '0 to ${(1 << bits) - 1}';
  }

  static AresValueType? fromName(String name) {
    for (final t in values) {
      if (t.name == name) return t;
    }
    return null;
  }
}

/// One configuration field: a characteristic the phone writes the value to
/// and on which the device indicates it when asked via Config Read.
class AresFieldSpec {
  const AresFieldSpec({
    required this.key,
    required this.label,
    required this.readId,
    required this.uuid,
    required this.type,
    required this.byteOrder,
    this.unit = '',
    this.siPrefixes = false,
    this.min,
    this.max,
    this.maxBytes = maxAttributeBytes,
    this.nulTerminated = true,
    this.readBackDelay = defaultReadBackDelay,
    this.notes,
  });

  /// Stable identifier (`bandwidth`).
  final String key;
  final String label;

  /// Id written to Config Read to request this field.
  final int readId;

  /// Full 128-bit UUID, lowercase.
  final String uuid;
  final AresValueType type;
  final Endian byteOrder;

  /// Display unit; also accepted (and ignored) as a suffix on input.
  final String unit;

  /// Numbers accept and display k / M / G multipliers (`2.412G`).
  final bool siPrefixes;

  /// Optional inclusive bounds for numeric fields.
  final num? min;
  final num? max;

  /// Strings: size of the firmware's buffer, terminator included. The most
  /// the device may indicate; writes are further capped by
  /// [maxAttributeBytes].
  final int maxBytes;

  /// Strings: a NUL follows the text on write, and on read the value ends at
  /// the first NUL (possibly several indications later).
  final bool nulTerminated;

  /// Wait between writing this field and reading it back to confirm: the
  /// field's own `readBackDelayMs`, else `configRead.readBackDelayMs`, else
  /// [defaultReadBackDelay].
  final Duration readBackDelay;
  final String? notes;

  /// Longest text (in UTF-8 bytes) one write can carry.
  int get maxWriteTextBytes =>
      math.min(maxBytes, maxAttributeBytes) - (nulTerminated ? 1 : 0);

  @override
  bool operator ==(Object other) => other is AresFieldSpec && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => 'AresFieldSpec($key: ${type.name})';
}

/// A write-only command characteristic with a fixed integer payload
/// (Config Read, Start).
class AresCommandSpec {
  const AresCommandSpec({
    required this.uuid,
    required this.type,
    required this.byteOrder,
  });

  final String uuid;
  final AresValueType type;
  final Endian byteOrder;
}

/// Config Read: the command plus the timing of the read-back it drives.
class AresConfigReadSpec extends AresCommandSpec {
  const AresConfigReadSpec({
    required super.uuid,
    required super.type,
    required super.byteOrder,
    this.readBackDelay = defaultReadBackDelay,
    this.timeout = defaultConfigReadTimeout,
  });

  /// Default wait between a write and its confirming read (fields can
  /// override it).
  final Duration readBackDelay;

  /// How long a read waits for the device's indication.
  final Duration timeout;
}

class AresSpec {
  const AresSpec({
    required this.byteOrder,
    required this.serviceUuid,
    required this.config,
    this.configRead,
    this.start,
    this.neighborUpdateUuid,
  });

  final Endian byteOrder;
  final String serviceUuid;

  /// Fields in display order.
  final List<AresFieldSpec> config;

  /// Absent → fields can't be read back.
  final AresConfigReadSpec? configRead;

  /// Absent → sessions can't be started.
  final AresCommandSpec? start;
  final String? neighborUpdateUuid;

  AresFieldSpec? field(String key) {
    for (final f in config) {
      if (f.key == key) return f;
    }
    return null;
  }

  /// Every characteristic UUID the spec defines.
  Set<String> get knownCharUuids => {
    for (final f in config) f.uuid,
    ?configRead?.uuid,
    ?start?.uuid,
    ?neighborUpdateUuid,
  };

  static AresSpec parse(String json) {
    final Object? root;
    try {
      root = jsonDecode(json);
    } on FormatException catch (e) {
      throw FormatException('spec is not valid JSON: ${e.message}');
    }
    if (root is! Map<String, dynamic>) {
      throw const FormatException('spec: top level must be an object');
    }
    return fromJson(root);
  }

  static AresSpec fromJson(Map<String, dynamic> json) {
    final r = _Reader(json, 'spec')
      ..allowKeys(const {
        'notes',
        'byteOrder',
        'service',
        'configRead',
        'config',
        'start',
        'neighborUpdate',
      });

    final byteOrder = switch (r.string('byteOrder', fallback: 'little')) {
      'little' => Endian.little,
      'big' => Endian.big,
      final other => throw FormatException(
        'spec.byteOrder: "$other" must be "little" or "big"',
      ),
    };

    AresValueType integerType(_Reader c) {
      final type = c.valueType('type');
      if (!type.isInteger) {
        throw FormatException(
          '${c.path}.type: must be an integer type, not ${type.name}',
        );
      }
      return type;
    }

    AresConfigReadSpec? configRead;
    final cr = r.optionalObject('configRead');
    if (cr != null) {
      cr.allowKeys(const {
        'uuid',
        'type',
        'readBackDelayMs',
        'timeoutMs',
        'notes',
      });
      configRead = AresConfigReadSpec(
        uuid: cr.uuid('uuid'),
        type: integerType(cr),
        byteOrder: byteOrder,
        readBackDelay:
            cr.optionalMillis('readBackDelayMs', min: 0) ??
            defaultReadBackDelay,
        timeout:
            cr.optionalMillis('timeoutMs', min: 1) ?? defaultConfigReadTimeout,
      );
    }

    AresCommandSpec? start;
    final st = r.optionalObject('start');
    if (st != null) {
      st.allowKeys(const {'uuid', 'type', 'notes'});
      start = AresCommandSpec(
        uuid: st.uuid('uuid'),
        type: integerType(st),
        byteOrder: byteOrder,
      );
    }
    final neighbor = r.optionalObject('neighborUpdate')
      ?..allowKeys(const {'uuid', 'notes'});

    final fields = <AresFieldSpec>[];
    final entries = r.objectList('config');
    if (entries.isEmpty) {
      throw const FormatException('spec.config: needs at least one field');
    }
    for (final f in entries) {
      fields.add(_field(f, byteOrder, configRead));
    }

    final spec = AresSpec(
      byteOrder: byteOrder,
      serviceUuid: r.uuid('service'),
      config: List.unmodifiable(fields),
      configRead: configRead,
      start: start,
      neighborUpdateUuid: neighbor?.uuid('uuid'),
    );
    _checkUnique(spec);
    return spec;
  }

  static AresFieldSpec _field(
    _Reader f,
    Endian byteOrder,
    AresConfigReadSpec? configRead,
  ) {
    f.allowKeys(const {
      'key',
      'label',
      'readId',
      'uuid',
      'type',
      'unit',
      'siPrefixes',
      'min',
      'max',
      'maxBytes',
      'nulTerminated',
      'readBackDelayMs',
      'notes',
    });
    if (configRead == null) {
      f.forbid(
        'readBackDelayMs',
        'needs configRead (without it no field is read back)',
      );
    }
    final readBackDelay =
        f.optionalMillis('readBackDelayMs', min: 0) ??
        configRead?.readBackDelay ??
        defaultReadBackDelay;
    final key = f.string('key');
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]*$').hasMatch(key)) {
      throw FormatException(
        '${f.path}.key: "$key" must be letters, digits and _, starting '
        'with a letter',
      );
    }
    final type = f.valueType('type');
    final readId = f.integer('readId');
    if (configRead != null && !configRead.type.fitsInt(readId)) {
      throw FormatException(
        '${f.path}.readId: $readId does not fit configRead.type '
        '${configRead.type.name}',
      );
    }

    if (type.isString) {
      for (final k in const ['siPrefixes', 'min', 'max']) {
        f.forbid(k, 'only applies to numeric fields');
      }
      final maxBytes = f.optionalInteger('maxBytes') ?? maxAttributeBytes;
      final nul = f.boolean('nulTerminated', fallback: true);
      if (maxBytes < (nul ? 2 : 1)) {
        throw FormatException(
          '${f.path}.maxBytes: $maxBytes leaves no room for text',
        );
      }
      return AresFieldSpec(
        key: key,
        label: f.string('label'),
        readId: readId,
        uuid: f.uuid('uuid'),
        type: type,
        byteOrder: byteOrder,
        unit: f.string('unit', fallback: ''),
        maxBytes: maxBytes,
        nulTerminated: nul,
        readBackDelay: readBackDelay,
        notes: f.optionalString('notes'),
      );
    }

    for (final k in const ['maxBytes', 'nulTerminated']) {
      f.forbid(k, 'only applies to string fields');
    }
    final min = f.optionalNumber('min');
    final max = f.optionalNumber('max');
    if (min != null && max != null && min > max) {
      throw FormatException('${f.path}: min $min is greater than max $max');
    }
    return AresFieldSpec(
      key: key,
      label: f.string('label'),
      readId: readId,
      uuid: f.uuid('uuid'),
      type: type,
      byteOrder: byteOrder,
      unit: f.string('unit', fallback: ''),
      siPrefixes: f.boolean('siPrefixes', fallback: false),
      min: min,
      max: max,
      readBackDelay: readBackDelay,
      notes: f.optionalString('notes'),
    );
  }

  static void _checkUnique(AresSpec spec) {
    void unique<T>(Iterable<(String, T)> items, String what) {
      final seen = <T, String>{};
      for (final (owner, value) in items) {
        final prev = seen[value];
        if (prev != null) {
          throw FormatException('spec: $owner and $prev share $what $value');
        }
        seen[value] = owner;
      }
    }

    unique([for (final f in spec.config) (f.key, f.key)], 'key');
    unique([for (final f in spec.config) (f.key, f.readId)], 'readId');
    unique([
      for (final f in spec.config) (f.key, f.uuid),
      if (spec.configRead != null) ('configRead', spec.configRead!.uuid),
      if (spec.start != null) ('start', spec.start!.uuid),
      if (spec.neighborUpdateUuid != null)
        ('neighborUpdate', spec.neighborUpdateUuid!),
    ], 'uuid');
  }
}

/// Typed access to one JSON object, with errors that name the JSON path.
class _Reader {
  _Reader(this.json, this.path);

  final Map<String, dynamic> json;
  final String path;

  static final RegExp _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  Never _fail(String key, String message) =>
      throw FormatException('$path.$key: $message');

  void allowKeys(Set<String> allowed) {
    for (final k in json.keys) {
      if (!allowed.contains(k)) {
        _fail(k, 'unknown key (allowed: ${allowed.join(', ')})');
      }
    }
  }

  void forbid(String key, String why) {
    if (json.containsKey(key)) _fail(key, why);
  }

  T? _get<T>(String key, String expected) {
    final v = json[key];
    if (v == null) return null;
    if (v is! T) _fail(key, 'must be $expected, got ${jsonEncode(v)}');
    return v;
  }

  String string(String key, {String? fallback}) =>
      _get<String>(key, 'a string') ?? fallback ?? _fail(key, 'is required');

  String? optionalString(String key) => _get<String>(key, 'a string');

  bool boolean(String key, {required bool fallback}) =>
      _get<bool>(key, 'true or false') ?? fallback;

  int? optionalInteger(String key) => _get<int>(key, 'a whole number');

  int integer(String key) => optionalInteger(key) ?? _fail(key, 'is required');

  num? optionalNumber(String key) => _get<num>(key, 'a number');

  /// A duration given in whole milliseconds, at least [min].
  Duration? optionalMillis(String key, {required int min}) {
    final ms = optionalInteger(key);
    if (ms == null) return null;
    if (ms < min) _fail(key, 'must be at least $min ms, got $ms');
    return Duration(milliseconds: ms);
  }

  String uuid(String key) {
    final s = string(key).toLowerCase();
    if (!_uuid.hasMatch(s)) {
      _fail(key, '"$s" is not a full 128-bit UUID (xxxxxxxx-xxxx-…)');
    }
    return s;
  }

  AresValueType valueType(String key) {
    final name = string(key);
    return AresValueType.fromName(name) ??
        _fail(
          key,
          'unknown type "$name" (one of '
          '${AresValueType.values.map((t) => t.name).join(', ')})',
        );
  }

  _Reader? optionalObject(String key) {
    final m = _get<Map<String, dynamic>>(key, 'an object');
    return m == null ? null : _Reader(m, '$path.$key');
  }

  List<_Reader> objectList(String key) {
    final list =
        _get<List<dynamic>>(key, 'a list') ?? _fail(key, 'is required');
    return [
      for (var i = 0; i < list.length; i++)
        if (list[i] is Map<String, dynamic>)
          _Reader(list[i] as Map<String, dynamic>, '$path.$key[$i]')
        else
          _fail('$key[$i]', 'must be an object'),
    ];
  }
}
