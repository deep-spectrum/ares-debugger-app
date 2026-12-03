import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;

import 'ares_spec.dart';

/// Wire codec for the Ares service, driven by [AresSpec]: configuration
/// values of any [AresValueType], the Config Read and Start commands, and
/// the (fixed-format) Neighbor Update notification.
///
/// Pure Dart (no BLE dependency) so every encoder/decoder is unit-testable.
///
/// How a configuration value moves:
/// - **Write**: write the encoded value to the field's own characteristic.
/// - **Read**: write the field's readId to Config Read; the device answers
///   with indication(s) on the field's own characteristic. Numbers fit in one
///   indication; a NUL-terminated string may span several, so incoming data
///   goes through an [AresConfigAssembler].

/// One configuration value: an `int` (integer types), `double` (float types)
/// or `String` (string), typed by its [field].
class AresConfigValue {
  AresConfigValue(this.field, this.value)
    : assert(
        field.type.isString
            ? value is String
            : field.type.isFloat
            ? value is double
            : value is int,
        '${field.key}: ${value.runtimeType} does not match ${field.type.name}',
      );

  final AresFieldSpec field;
  final Object value;

  /// Bytes to write to the field's characteristic.
  Uint8List encode() {
    if (field.type.isString) {
      final text = utf8.encode(value as String);
      return Uint8List.fromList(field.nulTerminated ? [...text, 0] : text);
    }
    return encodeNumber(field.type, value as num, field.byteOrder);
  }

  /// Plain form for a text field (`2412000000`, `-30`, `60`, `hello`).
  String toEditString() => switch (value) {
    final String s => s,
    final int i => '$i',
    final double d => formatNumber(
      field.type == AresValueType.float32 ? roundFloat32(d) : d,
    ),
    _ => '$value',
  };

  /// Human-friendly form with units (`2.412 GHz`, `-30 dBm`, `60 s`).
  String toDisplayString() {
    final v = value;
    if (v is String) return v.isEmpty ? '(empty)' : '"$v"';
    if (field.siPrefixes) {
      return formatSi(
        field.type == AresValueType.float32
            ? roundFloat32(v as double)
            : v as num,
        field.unit,
      );
    }
    return field.unit.isEmpty
        ? toEditString()
        : '${toEditString()} ${field.unit}';
  }

  /// Decodes one complete value of [field]. A NUL-terminated string is cut
  /// at its first NUL (or taken whole if it has none); for data arriving in
  /// pieces use [AresConfigAssembler] instead.
  static AresConfigValue decode(AresFieldSpec field, Uint8List bytes) {
    final t = field.type;
    if (t.isString) {
      final nul = field.nulTerminated ? bytes.indexOf(0) : -1;
      final text = nul < 0 ? bytes : Uint8List.sublistView(bytes, 0, nul);
      return AresConfigValue(field, utf8.decode(text, allowMalformed: true));
    }
    if (bytes.length != t.size) {
      throw FormatException(
        '${field.label}: expected ${t.size}-byte ${t.name}, '
        'got ${bytes.length} B',
      );
    }
    return AresConfigValue(field, decodeNumber(t, bytes, field.byteOrder));
  }

  /// Parses user input for [field]. Throws [FormatException] with a message
  /// suitable for showing directly to the user.
  static AresConfigValue parse(AresFieldSpec field, String text) {
    final t = field.type;
    final name = field.label;
    if (t.isString) {
      if (text.contains('\u0000')) {
        throw FormatException('$name: may not contain a NUL character');
      }
      final n = utf8.encode(text).length;
      final limit = field.maxWriteTextBytes;
      if (n > limit) {
        throw FormatException(
          '$name: $n bytes, but at most $limit fit in one GATT write'
          '${field.nulTerminated ? ' (plus the NUL terminator)' : ''}',
        );
      }
      return AresConfigValue(field, text);
    }

    final s = _stripUnit(text.trim(), field.unit);
    final num? parsed;
    if (field.siPrefixes) {
      parsed = parseSi(s);
    } else if (t.isFloat) {
      parsed = double.tryParse(s);
    } else {
      parsed = int.tryParse(s);
    }
    if (parsed == null || parsed.isNaN || parsed.isInfinite) {
      throw FormatException('$name: "$text" is not a number');
    }

    final Object value;
    if (t.isFloat) {
      final d = parsed.toDouble();
      if (t == AresValueType.float32 && d.abs() > _maxFloat32) {
        throw FormatException('$name: $d is too large for a float32');
      }
      value = d;
    } else {
      if (parsed is double && parsed != parsed.truncateToDouble()) {
        throw FormatException('$name: must be a whole number');
      }
      // double.toInt() clamps beyond the int64 range instead of failing.
      final tooBig = parsed is double && parsed.abs() >= 9.2233720368547758e18;
      final i = parsed.toInt();
      if (tooBig || !t.fitsInt(i)) {
        throw FormatException(
          '$name: must be a whole number from ${t.rangeText}',
        );
      }
      value = i;
    }

    final n = value as num;
    if (field.min != null && n < field.min!) {
      throw FormatException('$name: must be at least ${field.min}');
    }
    if (field.max != null && n > field.max!) {
      throw FormatException('$name: must be at most ${field.max}');
    }
    return AresConfigValue(field, value);
  }

  /// Same field and same bytes on the wire (so a float32 read back from the
  /// device equals the double that was written).
  @override
  bool operator ==(Object other) =>
      other is AresConfigValue &&
      other.field == field &&
      listEquals(other.encode(), encode());

  @override
  int get hashCode => Object.hash(field, Object.hashAll(encode()));

  @override
  String toString() => 'AresConfigValue(${field.key}, $value)';
}

const double _maxFloat32 = 3.4028234663852886e38;

/// Drops a trailing [unit] (case-insensitive) so `-30 dBm` and `60 s` parse.
String _stripUnit(String s, String unit) {
  if (unit.isEmpty || !s.toLowerCase().endsWith(unit.toLowerCase())) return s;
  return s.substring(0, s.length - unit.length).trim();
}

Uint8List encodeNumber(AresValueType t, num v, Endian e) {
  final b = ByteData(t.size!);
  switch (t) {
    case AresValueType.uint8:
      b.setUint8(0, v as int);
    case AresValueType.uint16:
      b.setUint16(0, v as int, e);
    case AresValueType.uint32:
      b.setUint32(0, v as int, e);
    case AresValueType.uint64:
      b.setUint64(0, v as int, e);
    case AresValueType.int8:
      b.setInt8(0, v as int);
    case AresValueType.int16:
      b.setInt16(0, v as int, e);
    case AresValueType.int32:
      b.setInt32(0, v as int, e);
    case AresValueType.int64:
      b.setInt64(0, v as int, e);
    case AresValueType.float32:
      b.setFloat32(0, v.toDouble(), e);
    case AresValueType.float64:
      b.setFloat64(0, v.toDouble(), e);
    case AresValueType.string:
      throw ArgumentError('encodeNumber: string is not a number type');
  }
  return b.buffer.asUint8List();
}

num decodeNumber(AresValueType t, Uint8List bytes, Endian e) {
  final b = ByteData.sublistView(bytes);
  return switch (t) {
    AresValueType.uint8 => b.getUint8(0),
    AresValueType.uint16 => b.getUint16(0, e),
    AresValueType.uint32 => b.getUint32(0, e),
    AresValueType.uint64 => _checkedUint64(b.getUint64(0, e)),
    AresValueType.int8 => b.getInt8(0),
    AresValueType.int16 => b.getInt16(0, e),
    AresValueType.int32 => b.getInt32(0, e),
    AresValueType.int64 => b.getInt64(0, e),
    AresValueType.float32 => b.getFloat32(0, e),
    AresValueType.float64 => b.getFloat64(0, e),
    AresValueType.string => throw ArgumentError(
      'decodeNumber: string is not a number type',
    ),
  };
}

int _checkedUint64(int v) {
  // Dart ints are signed 64-bit, so the top half of uint64 wraps negative.
  if (v < 0) throw const FormatException('uint64 value exceeds 2⁶³−1');
  return v;
}

/// Turns indications received on configuration characteristics back into
/// values.
///
/// Numbers and non-terminated strings are complete in one indication. A
/// NUL-terminated string may be split across several, so its bytes are
/// buffered (per field) until the terminator arrives; anything after the NUL
/// in that indication is ignored.
class AresConfigAssembler {
  final Map<String, BytesBuilder> _partial = {};

  /// Bytes received for [field] that are still waiting for a NUL.
  int pendingBytes(AresFieldSpec field) => _partial[field.key]?.length ?? 0;

  /// Feeds one indication received on [field]'s characteristic. Returns the
  /// value once complete, or null while a string is still waiting for its
  /// terminator. Throws [FormatException] on malformed data, after which any
  /// partial string for [field] is discarded.
  AresConfigValue? add(AresFieldSpec field, Uint8List indication) {
    if (!field.type.isString || !field.nulTerminated) {
      return AresConfigValue.decode(field, indication);
    }
    final buf = _partial.putIfAbsent(field.key, BytesBuilder.new);
    final nul = indication.indexOf(0);
    if (nul < 0) {
      final total = buf.length + indication.length;
      if (total > field.maxBytes) {
        _partial.remove(field.key);
        throw FormatException(
          '${field.label}: $total B without a NUL terminator '
          '(firmware buffer is ${field.maxBytes} B)',
        );
      }
      buf.add(indication);
      return null;
    }
    buf.add(Uint8List.sublistView(indication, 0, nul));
    _partial.remove(field.key);
    return AresConfigValue.decode(field, buf.takeBytes());
  }

  /// Drops a partially received string for [field], e.g. before a new read
  /// so the tail of a timed-out answer can't prefix the next one.
  void reset(AresFieldSpec field) => _partial.remove(field.key);
}

/// Request payload for Config Read: [field]'s readId as [configRead]'s type.
Uint8List encodeConfigReadRequest(
  AresCommandSpec configRead,
  AresFieldSpec field,
) => encodeNumber(configRead.type, field.readId, configRead.byteOrder);

/// Payload for Start: seconds from now, as [start]'s type.
Uint8List encodeStart(AresCommandSpec start, int secondsFromNow) {
  if (!start.type.fitsInt(secondsFromNow)) {
    throw ArgumentError.value(
      secondsFromNow,
      'secondsFromNow',
      'must fit in a ${start.type.name}',
    );
  }
  return encodeNumber(start.type, secondsFromNow, start.byteOrder);
}

/// One entry of a Neighbor Update notification.
class AresNeighbor {
  const AresNeighbor({required this.id, required this.readyFlag});

  /// uint16 neighbor id.
  final int id;

  /// Raw ready byte (spec: 0 = not ready, 1 = ready). Kept raw so the UI can
  /// show unexpected values instead of silently coercing them.
  final int readyFlag;

  bool get ready => readyFlag == 1;

  @override
  bool operator ==(Object other) =>
      other is AresNeighbor && other.id == id && other.readyFlag == readyFlag;

  @override
  int get hashCode => Object.hash(id, readyFlag);

  @override
  String toString() => 'AresNeighbor(id: $id, readyFlag: $readyFlag)';
}

/// Decoded Neighbor Update: `[uint8 n][{uint16 id, uint8 ready} × n]`.
class AresNeighborState {
  const AresNeighborState({required this.neighbors, this.trailingBytes = 0});

  final List<AresNeighbor> neighbors;

  /// Bytes beyond `1 + 3·n` that the decoder ignored; non-zero means the
  /// firmware sent more than its own count claims.
  final int trailingBytes;

  int get readyCount => neighbors.where((n) => n.ready).length;
  bool get allReady => neighbors.isNotEmpty && readyCount == neighbors.length;
}

AresNeighborState decodeNeighborUpdate(
  Uint8List data, {
  Endian byteOrder = Endian.little,
}) {
  if (data.isEmpty) {
    throw const FormatException('Neighbor Update is empty');
  }
  final n = data[0];
  final expected = 1 + 3 * n;
  if (data.length < expected) {
    throw FormatException(
      'Neighbor Update claims $n neighbors ($expected B) but is only '
      '${data.length} B',
    );
  }
  final bd = ByteData.sublistView(data);
  final neighbors = List<AresNeighbor>.generate(n, (i) {
    final off = 1 + 3 * i;
    return AresNeighbor(
      id: bd.getUint16(off, byteOrder),
      readyFlag: data[off + 2],
    );
  });
  return AresNeighborState(
    neighbors: neighbors,
    trailingBytes: data.length - expected,
  );
}

/// Parses a number with an optional k / M / G multiplier (case-insensitive;
/// `m` is mega — nothing here is configured in milli-units) and ignores
/// spaces, commas and underscores: `2412000000`, `2.412G`, `915.5m`, `1e9`.
/// Any unit suffix must already be stripped.
double? parseSi(String text) {
  var s = text.replaceAll(RegExp(r'[\s,_]'), '');
  if (s.isEmpty) return null;
  var mult = 1.0;
  final last = s[s.length - 1].toLowerCase();
  if (last == 'k') {
    mult = 1e3;
  } else if (last == 'm') {
    mult = 1e6;
  } else if (last == 'g') {
    mult = 1e9;
  }
  if (mult != 1.0) s = s.substring(0, s.length - 1);
  final v = double.tryParse(s);
  return v == null ? null : v * mult;
}

/// `2412000000, Hz` → `2.412 GHz`; `20000000, Hz` → `20 MHz`.
String formatSi(num value, String unit) {
  final v = value.toDouble();
  final u = unit.isEmpty ? '' : ' $unit';
  if (v.isNaN || v.isInfinite) return '$v$u';
  final a = v.abs();
  final (div, prefix) = a >= 1e9
      ? (1e9, 'G')
      : a >= 1e6
      ? (1e6, 'M')
      : a >= 1e3
      ? (1e3, 'k')
      : (1.0, '');
  final n = _trimZeros((v / div).toStringAsFixed(6));
  return unit.isEmpty ? '$n$prefix' : '$n $prefix$unit';
}

/// Integral doubles print without a trailing `.0`; others as-is.
String formatNumber(double v) {
  if (v.isNaN || v.isInfinite) return '$v';
  if (v == v.truncateToDouble() && v.abs() < 1e15) return v.toStringAsFixed(0);
  return v.toString();
}

/// A float32 widened to double shows noise digits (0.1 → 0.10000000149…);
/// 7 significant digits is all a float32 holds.
double roundFloat32(double v) =>
    v.isFinite ? double.parse(v.toStringAsPrecision(7)) : v;

String _trimZeros(String s) =>
    s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
