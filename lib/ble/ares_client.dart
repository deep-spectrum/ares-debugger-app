import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ares_config.dart';
import 'ares_packet_log.dart';
import 'ares_session.dart';
import 'ares_spec.dart';

/// Owns the connection to one Ares device, laid out as [spec] describes.
///
/// On connect it discovers the Ares service, subscribes to the indications
/// on each configuration characteristic (that's where Config Read answers
/// arrive) and to Neighbor Update, then reads every field. After that it
/// offers [writeConfig], [readConfig] / [readAllConfig], and the session
/// control plane: [startSession] / [session].
///
/// Each characteristic is checked on its own, so a firmware that's missing
/// one (or declares it without Indicate) still gets every feature that does
/// work; the gaps are listed in [setupWarnings].
///
/// All BLE operations go through one FIFO queue ([busy] is true while any is
/// in flight), so a Config Read never has more than one answer outstanding.
///
/// After [dispose], queued operations fail without touching the device and
/// nothing is notified or subscribed.
class AresClient extends ChangeNotifier {
  AresClient(this.device, this.spec);

  final BluetoothDevice device;
  final AresSpec spec;

  /// Every packet in either direction.
  final AresPacketLog log = AresPacketLog();

  BluetoothConnectionState connectionState =
      BluetoothConnectionState.disconnected;
  String status = 'Connecting…';
  int? mtu;

  /// Most recent failure of any kind; cleared by the next successful
  /// operation.
  String? lastError;

  // --- What the firmware exposes (valid once [discovered]) ---------------

  bool discovered = false;

  /// Fields whose characteristic accepts writes.
  final Set<AresFieldSpec> writableConfig = {};

  /// Fields whose characteristic we're subscribed to, i.e. where a Config
  /// Read answer can arrive.
  final Set<AresFieldSpec> indicatingConfig = {};

  /// Config Read is in the spec, present and writable.
  bool hasConfigRead = false;
  bool hasStart = false;
  bool hasNeighbors = false;

  /// Characteristics in the Ares service that the spec doesn't define, as
  /// `uuid [properties]`.
  final List<String> unknownCharacteristics = [];

  /// Spec features this firmware is missing or that failed to set up, one
  /// line each, e.g. `Duration: no Indicate property, can't be read back`.
  final List<String> setupWarnings = [];

  bool canWrite(AresFieldSpec f) => writableConfig.contains(f);
  bool canRead(AresFieldSpec f) =>
      hasConfigRead && indicatingConfig.contains(f);
  bool get canReadAny => spec.config.any(canRead);
  bool get canWriteAny => writableConfig.isNotEmpty;

  /// One-line summary of what works, for the status card.
  String get featureSummary {
    final n = spec.config.length;
    final readable = spec.config.where(canRead).length;
    return [
      'config $readable/$n readable, ${writableConfig.length}/$n writable',
      if (hasStart) 'start',
      if (hasNeighbors) 'neighbor updates',
    ].join(' · ');
  }

  // --- Configuration state ------------------------------------------------

  /// Latest value of each field as indicated by the device.
  final Map<AresFieldSpec, AresConfigValue> deviceConfig = {};
  final Map<AresFieldSpec, DateTime> deviceConfigAt = {};

  /// Latest value we successfully wrote for each field.
  final Map<AresFieldSpec, AresConfigValue> lastWritten = {};
  final Map<AresFieldSpec, DateTime> lastWrittenAt = {};

  /// Writes waiting out their field's read-back delay (see
  /// [writeAndConfirm]). Any newer write to the field removes its entry,
  /// superseding that confirmation.
  final Map<AresFieldSpec, AresPendingConfirm> pendingConfirm = {};

  // --- Session control plane ------------------------------------------------

  /// The measurement session this app knows about. [startSession] moves it
  /// to requested; the device's live/ended signalling (not yet in the spec)
  /// will call [AresSession.markLive] / [AresSession.markEnded].
  final AresSession session = AresSession();

  AresNeighborState? neighbors;
  DateTime? neighborsUpdatedAt;

  // --- Internals ------------------------------------------------------------

  final Map<Guid, BluetoothCharacteristic> _chars = {};
  final List<StreamSubscription> _subs = [];
  final AresConfigAssembler _assembler = AresConfigAssembler();

  int _inFlight = 0;
  Future<void> _queue = Future.value();
  _PendingRead? _pendingRead;
  bool _disposed = false;

  /// True while any BLE operation is queued or in flight.
  bool get busy => _inFlight > 0;

  /// Work started before [dispose] (a connect, a queued op, a read-back
  /// delay) can finish afterwards; it must not notify a disposed notifier.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  BluetoothCharacteristic? _char(String? uuid) =>
      uuid == null ? null : _chars[Guid(uuid)];

  Future<void> connectAndListen() async {
    _subs.add(
      device.connectionState.listen((s) {
        connectionState = s;
        if (s == BluetoothConnectionState.disconnected) {
          status = 'Disconnected';
          _failPendingRead(StateError('device disconnected'));
        }
        notifyListeners();
      }),
    );

    try {
      // License.nonprofit: ARENA / WiSE Lab research use. Switch to
      // License.commercial if this app is ever distributed commercially.
      await device.connect(license: License.nonprofit, mtu: 512);
      if (_disposed) return _dropLateConnection();
      _subs.add(
        device.mtu.listen((m) {
          mtu = m;
          notifyListeners();
        }),
      );

      status = 'Discovering services…';
      notifyListeners();
      final services = await device.discoverServices();
      if (_disposed) return _dropLateConnection();

      final serviceUuid = Guid(spec.serviceUuid);
      final ares = services.where((s) => s.uuid == serviceUuid);
      if (ares.isEmpty) {
        status = 'Ares service not found on device';
        discovered = true;
        notifyListeners();
        return;
      }

      await _setUpCharacteristics(ares.first);
      if (_disposed) return _dropLateConnection();
      status = 'Connected';
      discovered = true;
      notifyListeners();

      // Enumerate the current configuration as soon as we can hear answers.
      if (canReadAny) unawaited(readAllConfig());
    } catch (e) {
      status = 'Error: $e';
      notifyListeners();
    }
  }

  /// The screen closed (and disconnected) while a connect step was still
  /// running, and it finished anyway: drop the link nobody is using.
  Future<void> _dropLateConnection() => disconnect();

  Future<void> _setUpCharacteristics(BluetoothService service) async {
    _chars.clear();
    unknownCharacteristics.clear();
    setupWarnings.clear();
    writableConfig.clear();
    indicatingConfig.clear();
    hasNeighbors = false;

    final known = spec.knownCharUuids;
    for (final c in service.characteristics) {
      _chars[c.uuid] = c;
      if (!known.contains(c.uuid.str128)) {
        unknownCharacteristics.add('${c.uuid.str} [${_describeProps(c)}]');
      }
    }

    for (final f in spec.config) {
      final c = _char(f.uuid);
      if (c == null) {
        setupWarnings.add('${f.label}: characteristic missing');
        continue;
      }
      if (_writable(c)) {
        writableConfig.add(f);
      } else {
        setupWarnings.add('${f.label}: not writable');
      }
      if (!_subscribable(c)) {
        setupWarnings.add(
          "${f.label}: no Indicate property, can't be read back",
        );
        continue;
      }
      try {
        await _subscribe(c, (data) => _onConfigIndication(f, data));
        indicatingConfig.add(f);
      } catch (e) {
        setupWarnings.add('${f.label}: subscribe failed ($e)');
      }
    }

    final configRead = _char(spec.configRead?.uuid);
    hasConfigRead = configRead != null && _writable(configRead);
    if (!hasConfigRead) {
      setupWarnings.add(
        spec.configRead == null
            ? "Config Read: not in the spec, so fields can't be read back"
            : 'Config Read: ${configRead == null ? 'missing' : 'not writable'}'
                  ", so fields can't be read back",
      );
    }

    final start = _char(spec.start?.uuid);
    hasStart = start != null && _writable(start);
    if (!hasStart) {
      setupWarnings.add(
        spec.start == null
            ? 'Start: not in the spec'
            : 'Start: ${start == null ? 'missing' : 'not writable'}',
      );
    }

    if (spec.neighborUpdateUuid != null) {
      final nb = _char(spec.neighborUpdateUuid);
      if (nb == null || !_subscribable(nb)) {
        setupWarnings.add(
          'Neighbor Update: ${nb == null ? 'missing' : 'no Notify property'}',
        );
      } else {
        try {
          await _subscribe(nb, _onNeighborUpdate);
          hasNeighbors = true;
        } catch (e) {
          setupWarnings.add('Neighbor Update: subscribe failed ($e)');
        }
      }
    }
  }

  /// Accepts either kind of write; [_write] uses whichever it declares.
  static bool _writable(BluetoothCharacteristic c) =>
      c.properties.write || c.properties.writeWithoutResponse;

  /// Writes [bytes] with response if [c] declares it, otherwise without
  /// response (the only kind it allows). With response, a payload over
  /// MTU−3 goes as a long (prepared) write; without, it has to fit.
  Future<void> _write(BluetoothCharacteristic c, List<int> bytes) async {
    final max = device.mtuNow - 3;
    if (c.properties.write) {
      await c.write(bytes, allowLongWrite: bytes.length > max);
      return;
    }
    if (bytes.length > max) {
      throw StateError(
        '${bytes.length} B is too long for this characteristic, which only '
        'takes writes without response (at most $max B at MTU '
        '${device.mtuNow})',
      );
    }
    await c.write(bytes, withoutResponse: true);
  }

  static bool _subscribable(BluetoothCharacteristic c) =>
      c.properties.indicate || c.properties.notify;

  static String _describeProps(BluetoothCharacteristic c) {
    final p = c.properties;
    return [
      if (p.read) 'read',
      if (p.write) 'write',
      if (p.writeWithoutResponse) 'write-no-rsp',
      if (p.notify) 'notify',
      if (p.indicate) 'indicate',
    ].join(' ');
  }

  Future<void> _subscribe(
    BluetoothCharacteristic c,
    void Function(Uint8List data) handler,
  ) async {
    if (_disposed) throw StateError('client disposed');
    _subs.add(c.onValueReceived.listen((v) => handler(Uint8List.fromList(v))));
    // flutter_blue_plus writes CCCD 0x01 or 0x02 depending on which of
    // notify/indicate the characteristic declares.
    await c.setNotifyValue(true);
  }

  // --- Configuration operations ----------------------------------------------

  /// Writes [value] to its characteristic (see [_write] for long values).
  /// Supersedes any read-back still pending for the field.
  Future<void> writeConfig(AresConfigValue value) {
    final f = value.field;
    return _enqueue('Write ${f.label}', () async {
      if (!canWrite(f)) {
        throw StateError('${f.label} is not writable on this firmware');
      }
      final bytes = value.encode();
      log.tx(f.label, bytes, note: value.toDisplayString());
      await _write(_char(f.uuid)!, bytes);
      lastWritten[f] = value;
      lastWrittenAt[f] = DateTime.now();
      pendingConfirm.remove(f);
    });
  }

  /// Writes [value], then, if [readBack] and the field can be read back,
  /// waits the field's [AresFieldSpec.readBackDelay] and reads it to confirm.
  ///
  /// The wait is because the device applies a setting asynchronously, down
  /// through the driver, so an immediate read would see the old value. While
  /// waiting, the write is in [pendingConfirm].
  ///
  /// Calls for different fields can run at once: the writes queue in order
  /// and each field waits out its own delay. Throws if the write fails; a
  /// failed read-back is [AresWriteStatus.readFailed]. [onWritten] runs once
  /// the write has succeeded, before any delay.
  Future<AresWriteResult> writeAndConfirm(
    AresConfigValue value, {
    bool readBack = true,
    void Function()? onWritten,
  }) async {
    final f = value.field;
    await writeConfig(value);
    onWritten?.call();
    if (!readBack || !canRead(f)) {
      return AresWriteResult(value, AresWriteStatus.written);
    }
    final pending = AresPendingConfirm(
      value,
      DateTime.now().add(f.readBackDelay),
    );
    pendingConfirm[f] = pending;
    notifyListeners();
    bool current() => identical(pendingConfirm[f], pending);
    try {
      await Future<void>.delayed(f.readBackDelay);
      if (!current()) return AresWriteResult(value, AresWriteStatus.superseded);
      final back = await readConfig(f);
      // A newer write queued ahead of this read would make it read that.
      if (!current()) return AresWriteResult(value, AresWriteStatus.superseded);
      return AresWriteResult(
        value,
        back == value ? AresWriteStatus.verified : AresWriteStatus.differs,
        readBack: back,
      );
    } catch (e) {
      // Once replaced, this write's outcome no longer matters.
      if (!current()) return AresWriteResult(value, AresWriteStatus.superseded);
      return AresWriteResult(value, AresWriteStatus.readFailed, error: e);
    } finally {
      if (current()) {
        pendingConfirm.remove(f);
        notifyListeners();
      }
    }
  }

  /// Asks the device for the current value of [field]: writes its readId to
  /// Config Read and waits for the answer to be indicated on [field]'s own
  /// characteristic.
  Future<AresConfigValue> readConfig(AresFieldSpec field) {
    return _enqueue('Read ${field.label}', () async {
      if (!canRead(field)) {
        throw StateError(
          hasConfigRead
              ? '${field.label} does not indicate on this firmware'
              : 'Config Read is not available on this firmware',
        );
      }
      final configRead = spec.configRead!;
      _assembler.reset(field);
      final pending = _PendingRead(field);
      _pendingRead = pending;
      try {
        final req = encodeConfigReadRequest(configRead, field);
        log.tx('Config Read', req, note: 'request ${field.label}');
        await _write(_char(configRead.uuid)!, req);
        return await pending.completer.future.timeout(
          configRead.timeout,
          onTimeout: () => throw TimeoutException(
            'no ${field.label} indication within '
            '${configRead.timeout.inMilliseconds} ms',
          ),
        );
      } finally {
        if (identical(_pendingRead, pending)) _pendingRead = null;
      }
    });
  }

  /// Reads every readable field in turn. Individual failures don't stop the
  /// sweep; they're returned by field (and recorded in [lastError]).
  Future<Map<AresFieldSpec, Object>> readAllConfig() async {
    final failures = <AresFieldSpec, Object>{};
    for (final f in spec.config.where(canRead)) {
      if (_disposed) break;
      try {
        await readConfig(f);
      } catch (e) {
        failures[f] = e;
      }
    }
    return failures;
  }

  /// Requests a measurement session starting [secondsFromNow] seconds ahead
  /// by writing Start. The session is only [AresSessionPhase.requested]
  /// afterwards; the device has to signal that it's live.
  Future<void> startSession(int secondsFromNow) {
    return _enqueue('Start session', () async {
      if (!hasStart) throw StateError('Start is not writable on this firmware');
      if (session.active) {
        throw StateError('a session is already ${session.phase.name}');
      }
      final bytes = encodeStart(spec.start!, secondsFromNow);
      log.tx('Start', bytes, note: 'session in $secondsFromNow s');
      await _write(_char(spec.start!.uuid)!, bytes);
      session.request(secondsFromNow, DateTime.now());
    });
  }

  /// Forgets the local session state (e.g. one stuck in requested because
  /// the device never signalled). Sends nothing to the device.
  void clearSession() {
    session.reset();
    notifyListeners();
  }

  /// Runs [op] after everything queued before it, tracking [busy] and
  /// [lastError]. Errors propagate to the caller but never break the queue.
  Future<T> _enqueue<T>(String what, Future<T> Function() op) async {
    _inFlight++;
    notifyListeners();
    final previous = _queue;
    final done = Completer<void>();
    _queue = done.future;
    try {
      await previous;
      // Ops queued before dispose mustn't reach the device afterwards.
      if (_disposed) throw StateError('client disposed');
      final result = await op();
      lastError = null;
      return result;
    } catch (e) {
      lastError = '$what failed: $e';
      rethrow;
    } finally {
      _inFlight--;
      done.complete();
      notifyListeners();
    }
  }

  // --- Incoming indications / notifications ------------------------------------

  /// Any indication on a configuration characteristic updates
  /// [deviceConfig], whether it answers a Config Read or arrives unasked.
  void _onConfigIndication(AresFieldSpec field, Uint8List data) {
    final name = field.label;
    try {
      final value = _assembler.add(field, data);
      if (value == null) {
        log.rx(
          name,
          data,
          note:
              'partial, ${_assembler.pendingBytes(field)} B so far '
              '(waiting for NUL)',
        );
        return;
      }
      final now = DateTime.now();
      deviceConfig[field] = value;
      deviceConfigAt[field] = now;
      final p = _pendingRead;
      final duringRead =
          p != null && p.field == field && !p.completer.isCompleted;
      log.rx(
        name,
        data,
        note:
            '$name = ${value.toDisplayString()} · '
            '${_indicationContext(field, duringRead, now)}',
      );
      if (duringRead) p.completer.complete(value);
    } on FormatException catch (e) {
      log.rx(name, data, note: 'undecodable: ${e.message}');
      lastError = e.message;
      if (_pendingRead?.field == field) _failPendingRead(e);
    }
    notifyListeners();
  }

  /// For the log: whether an indication arrived while a Config Read for the
  /// field was outstanding (so it is probably the answer) or unasked, and how
  /// soon after the field's last write. Tells a device-side echo, such as a
  /// clamped value, apart from a read reply, and times the round trip.
  String _indicationContext(
    AresFieldSpec field,
    bool duringRead,
    DateTime now,
  ) {
    final parts = [duringRead ? 'while Config Read pending' : 'unasked'];
    final writtenAt = lastWrittenAt[field];
    if (writtenAt != null) {
      final ms = now.difference(writtenAt).inMilliseconds;
      if (ms < 60000) parts.add('$ms ms after write');
    }
    return parts.join(', ');
  }

  void _onNeighborUpdate(Uint8List data) {
    try {
      final n = decodeNeighborUpdate(data, byteOrder: spec.byteOrder);
      neighbors = n;
      neighborsUpdatedAt = DateTime.now();
      log.rx(
        'Neighbor Update',
        data,
        note:
            '${n.readyCount}/${n.neighbors.length} ready'
            '${n.trailingBytes > 0 ? ', ${n.trailingBytes} B extra' : ''}',
      );
    } on FormatException catch (e) {
      log.rx('Neighbor Update', data, note: 'undecodable: ${e.message}');
      lastError = 'Neighbor Update: ${e.message}';
    }
    notifyListeners();
  }

  void _failPendingRead(Object error) {
    final p = _pendingRead;
    if (p != null && !p.completer.isCompleted) {
      p.completer.completeError(error);
    }
  }

  Future<void> disconnect() async {
    try {
      await device.disconnect();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _failPendingRead(StateError('client disposed'));
    pendingConfirm.clear();
    log.dispose();
    super.dispose();
  }
}

/// What became of an [AresClient.writeAndConfirm].
enum AresWriteStatus {
  /// Written and not read back: read-back was off, or the field can't be
  /// read.
  written,

  /// Read back after the field's delay and equal to what was written.
  verified,

  /// Read back after the delay, but different ([AresWriteResult.readBack]).
  /// The device may have clamped it to its bounds.
  differs,

  /// A newer write to the field replaced this one before it was confirmed.
  superseded,

  /// Written, but the read-back failed ([AresWriteResult.error]).
  readFailed,
}

class AresWriteResult {
  const AresWriteResult(this.value, this.status, {this.readBack, this.error});

  final AresConfigValue value;
  final AresWriteStatus status;
  final AresConfigValue? readBack;
  final Object? error;
}

/// A write waiting out its field's read-back delay.
class AresPendingConfirm {
  AresPendingConfirm(this.value, this.due);

  final AresConfigValue value;

  /// When the confirming read is due.
  final DateTime due;
}

class _PendingRead {
  _PendingRead(this.field);

  final AresFieldSpec field;
  final Completer<AresConfigValue> completer = Completer<AresConfigValue>();
}
