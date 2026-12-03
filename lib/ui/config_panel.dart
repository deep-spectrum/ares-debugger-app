import 'dart:convert';

import 'package:flutter/material.dart';

import '../ble/ares_client.dart';
import '../ble/ares_config.dart';
import '../ble/ares_spec.dart';

/// The Configure tab: one editable field per entry in the spec's `config`
/// list, filled from the device and writable individually or all at once.
class ConfigPanel extends StatefulWidget {
  const ConfigPanel({super.key, required this.client});

  final AresClient client;

  @override
  State<ConfigPanel> createState() => _ConfigPanelState();
}

class _ConfigPanelState extends State<ConfigPanel>
    with AutomaticKeepAliveClientMixin {
  late final Map<AresFieldSpec, TextEditingController> _ctrls;

  /// Last text we put in each field ourselves (from a device read or a
  /// write); if the field differs, the user has edited it.
  final Map<AresFieldSpec, String> _synced = {};

  /// When the device value last copied into each field was reported, so
  /// each value is copied once. Otherwise a field that was just written
  /// (and so isn't "edited") would be reset to the old device value on the
  /// client's next update.
  final Map<AresFieldSpec, DateTime> _appliedAt = {};

  /// Follow each write with a Config Read. Off, a write goes out alone, so
  /// whatever the device indicates afterwards (e.g. a clamped value) shows
  /// in the log as unasked.
  bool _readBack = true;

  AresClient get client => widget.client;
  List<AresFieldSpec> get fields => client.spec.config;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _ctrls = {for (final f in fields) f: TextEditingController()};
    // String fields show a live byte counter.
    for (final f in fields.where((f) => f.type.isString)) {
      _ctrls[f]!.addListener(_rebuild);
    }
    client.addListener(_syncFromDevice);
    _syncFromDevice();
  }

  @override
  void dispose() {
    client.removeListener(_syncFromDevice);
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  /// Fills untouched fields with new values the device reported (e.g. from
  /// the automatic read-all on connect, or a write's read-back). Fields the
  /// user has edited are left alone so a late indication can't clobber
  /// their input, and so are fields whose write is waiting out its delay:
  /// until it's applied the device may still report the old value. (The
  /// client notifies again when the wait ends, so the confirmed value then
  /// lands.)
  void _syncFromDevice() {
    for (final f in fields) {
      final at = client.deviceConfigAt[f];
      if (at == null || at == _appliedAt[f]) continue;
      if (client.pendingConfirm.containsKey(f)) continue;
      final ctrl = _ctrls[f]!;
      final userEdited = _synced.containsKey(f)
          ? ctrl.text != _synced[f]
          : ctrl.text.isNotEmpty;
      if (!userEdited) _applyDevice(f);
    }
  }

  /// Puts the device's latest value for [f] in its field.
  void _applyDevice(AresFieldSpec f) {
    final v = client.deviceConfig[f];
    final at = client.deviceConfigAt[f];
    if (v == null || at == null) return;
    _setField(f, v.toEditString());
    _appliedAt[f] = at;
  }

  void _setField(AresFieldSpec f, String text) {
    _synced[f] = text;
    if (_ctrls[f]!.text != text) _ctrls[f]!.text = text;
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _readOne(AresFieldSpec f) async {
    try {
      await client.readConfig(f);
      if (mounted) _applyDevice(f);
    } catch (e) {
      _snack('Read ${f.label} failed: $e');
    }
  }

  Future<void> _readAll() async {
    final failures = await client.readAllConfig();
    if (!mounted) return;
    // An explicit read replaces whatever was typed, but only where the read
    // worked (a failed one would put back a stale value) and not on a field
    // whose write is still waiting to be applied (its read-back will).
    for (final f in fields.where(client.canRead)) {
      if (failures.containsKey(f) || client.pendingConfirm.containsKey(f)) {
        continue;
      }
      _applyDevice(f);
    }
    if (failures.isNotEmpty) {
      _snack(
        [
          for (final e in failures.entries) '${e.key.label}: ${e.value}',
        ].join('\n'),
      );
    }
  }

  AresConfigValue? _parseField(AresFieldSpec f) {
    try {
      return AresConfigValue.parse(f, _ctrls[f]!.text);
    } on FormatException catch (e) {
      _snack(e.message);
      return null;
    }
  }

  Future<void> _writeOne(AresFieldSpec f) async {
    final v = _parseField(f);
    if (v == null) return;
    await _writeValues([v]);
  }

  Future<void> _writeAll() async {
    final values = <AresConfigValue>[];
    for (final f in fields) {
      if (!client.canWrite(f)) continue;
      final v = _parseField(f);
      if (v == null) return; // don't half-apply a set with a typo in it
      values.add(v);
    }
    await _writeValues(values);
  }

  /// Writes [values] and, if [_readBack] is on, confirms each once its
  /// field's read-back delay is up ([AresClient.writeAndConfirm]). A value
  /// that reads back different is a warning, not an error: the device may
  /// have clamped it to its bounds.
  Future<void> _writeValues(List<AresConfigValue> values) async {
    final readBack = _readBack;
    final problems = <String>[];
    var verified = 0;

    /// Once the write has gone through, show the canonical form of what was
    /// sent (e.g. `2.412G` → Hz). The field then counts as unedited, so the
    /// device value it already had must count as seen, or [_syncFromDevice]
    /// would put that old value back. A failed write leaves the text, still
    /// marked edited, alone.
    void written(AresConfigValue v) {
      if (!mounted) return;
      final f = v.field;
      _setField(f, v.toEditString());
      final at = client.deviceConfigAt[f];
      if (at != null) _appliedAt[f] = at;
    }

    Future<void> one(AresConfigValue v) async {
      final label = v.field.label;
      final AresWriteResult r;
      try {
        r = await client.writeAndConfirm(
          v,
          readBack: readBack,
          onWritten: () => written(v),
        );
      } catch (e) {
        problems.add('$label: write failed ($e)');
        return;
      }
      switch (r.status) {
        case AresWriteStatus.verified:
          verified++;
        case AresWriteStatus.differs:
          problems.add(
            '$label: device reports ${r.readBack!.toDisplayString()}, '
            'wrote ${v.toDisplayString()} (may be clamped)',
          );
        case AresWriteStatus.readFailed:
          problems.add('$label: read-back failed (${r.error})');
        case AresWriteStatus.written:
        case AresWriteStatus.superseded:
          break;
      }
    }

    // Started together: the client sends the writes back to back, then
    // each field waits out its own delay before its read-back.
    await Future.wait(values.map(one));
    if (!mounted) return;
    if (problems.isNotEmpty) {
      _snack(problems.join('\n'));
    } else if (values.length > 1) {
      _snack(
        'Wrote ${values.length} values'
        '${readBack ? ', $verified verified' : ''}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        if (!client.discovered) return _waiting(context);
        return ListView(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
          children: [
            if (!client.canReadAny && !client.canWriteAny)
              _missingBanner(context),
            _configCard(context),
          ],
        );
      },
    );
  }

  Widget _waiting(BuildContext context) {
    final failed = client.status.startsWith('Error');
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (failed)
              Icon(
                Icons.error_outline,
                size: 40,
                color: Theme.of(context).colorScheme.error,
              )
            else
              const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(client.status, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _missingBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      child: ListTile(
        leading: Icon(Icons.warning_amber, color: scheme.onErrorContainer),
        title: Text(
          'No usable configuration characteristics on this device',
          style: TextStyle(color: scheme.onErrorContainer),
        ),
        subtitle: client.unknownCharacteristics.isEmpty
            ? null
            : Text(
                'Unrecognised: ${client.unknownCharacteristics.join('; ')}',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
      ),
    );
  }

  Widget _configCard(BuildContext context) {
    final canRead = client.canReadAny && !client.busy;
    final canWrite = client.canWriteAny && !client.busy;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  'Configuration',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                if (client.busy || client.pendingConfirm.isNotEmpty)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: canRead ? _readAll : null,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('Read all'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: canWrite ? _writeAll : null,
                    icon: const Icon(Icons.upload_outlined),
                    label: const Text('Write all'),
                  ),
                ),
              ],
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Read back after write'),
              subtitle: Text(
                _readBack
                    ? '${_readBackWait()} for the device to apply it, then '
                          'reads it'
                    : 'Write only: any reply in the Log came from the device '
                          'unasked',
              ),
              value: _readBack,
              onChanged: (v) => setState(() => _readBack = v),
            ),
            const SizedBox(height: 8),
            for (final f in fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _configField(context, f),
              ),
          ],
        ),
      ),
    );
  }

  /// "Waits 5 s", or a per-field note when the spec gives fields different
  /// delays.
  String _readBackWait() {
    final delays = {for (final f in fields) f.readBackDelay};
    if (delays.length != 1) return "Waits each field's read-back delay";
    final s = delays.single.inMilliseconds / 1000;
    return 'Waits ${s == s.roundToDouble() ? s.toInt() : s} s';
  }

  Widget _configField(BuildContext context, AresFieldSpec f) {
    final writable = client.canWrite(f);
    final readable = client.canRead(f);
    final busy = client.busy;
    final device = client.deviceConfig[f];
    final deviceAt = client.deviceConfigAt[f];
    final written = client.lastWritten[f];
    final writtenAt = client.lastWrittenAt[f];

    final confirmAt = client.pendingConfirm[f]?.due;

    final helper = <String>[];
    var clamped = false;
    if (device == null) {
      helper.add(readable ? 'Not read yet' : "Can't be read back");
    } else {
      helper.add('Device: ${device.toDisplayString()} at ${_hms(deviceAt!)}');
    }
    if (written != null && writtenAt != null) {
      final wrote = 'wrote ${written.toDisplayString()} at ${_hms(writtenAt)}';
      final replied = deviceAt != null && !deviceAt.isBefore(writtenAt);
      if (confirmAt != null) {
        // Anything heard before the read-back is due may predate the device
        // applying the write, so don't judge it yet.
        helper.add('$wrote, reading back at ${_hms(confirmAt)}');
      } else if (!replied) {
        helper.add('$wrote, no reply since');
      } else if (device == written) {
        helper.add('verified');
      } else {
        clamped = true;
        helper.add('⚠ $wrote, device may have clamped it');
      }
    }
    if (!writable) helper.add('not writable');
    if (f.type.isString) {
      helper.add(
        '${utf8.encode(_ctrls[f]!.text).length}/${f.maxWriteTextBytes} bytes',
      );
    }

    return TextField(
      controller: _ctrls[f],
      minLines: 1,
      maxLines: f.type.isString ? 3 : 1,
      keyboardType: _keyboard(f),
      decoration: InputDecoration(
        labelText: f.unit.isEmpty ? f.label : '${f.label} (${f.unit})',
        hintText: _hint(f),
        helperText: helper.join(' · '),
        helperMaxLines: 3,
        helperStyle: clamped ? TextStyle(color: Colors.orange.shade800) : null,
        border: const OutlineInputBorder(),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: confirmAt == null
                  ? 'Read from device'
                  : 'Waiting for the device to apply the write',
              icon: const Icon(Icons.download_outlined),
              // Before the delay is up the device may still report the old
              // value, which would replace the written one in the field.
              onPressed: readable && !busy && confirmAt == null
                  ? () => _readOne(f)
                  : null,
            ),
            IconButton(
              tooltip: 'Write to device',
              icon: const Icon(Icons.upload_outlined),
              onPressed: writable && !busy ? () => _writeOne(f) : null,
            ),
          ],
        ),
      ),
    );
  }

  static TextInputType _keyboard(AresFieldSpec f) {
    // SI suffixes (2.412G) need letters.
    if (f.type.isString || f.siPrefixes) return TextInputType.text;
    return TextInputType.numberWithOptions(
      decimal: f.type.isFloat,
      signed: f.type.signed || f.type.isFloat,
    );
  }

  static String? _hint(AresFieldSpec f) {
    if (f.type.isString) return null;
    final parts = <String>[
      if (f.siPrefixes) 'k / M / G ok, e.g. 2.412G',
      if (f.min != null) 'min ${f.min}',
      if (f.max != null) 'max ${f.max}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

String _hms(DateTime t) => t.toIso8601String().substring(11, 19);
