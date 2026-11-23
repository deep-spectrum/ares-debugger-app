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

  /// Fills untouched fields with values the device reported (e.g. from the
  /// automatic read-all on connect). Fields the user has edited are left
  /// alone so a late indication can't clobber their input.
  void _syncFromDevice() {
    for (final f in fields) {
      final v = client.deviceConfig[f];
      if (v == null) continue;
      final ctrl = _ctrls[f]!;
      final userEdited = _synced.containsKey(f)
          ? ctrl.text != _synced[f]
          : ctrl.text.isNotEmpty;
      if (!userEdited) _setField(f, v.toEditString());
    }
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
      final v = await client.readConfig(f);
      _setField(f, v.toEditString());
    } catch (e) {
      _snack('Read ${f.label} failed: $e');
    }
  }

  Future<void> _readAll() async {
    final failures = await client.readAllConfig();
    // An explicit read replaces whatever was typed.
    for (final f in fields) {
      final v = client.deviceConfig[f];
      if (v != null) _setField(f, v.toEditString());
    }
    if (failures.isNotEmpty) _snack(failures.join('\n'));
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
    await _writeAndVerify([v]);
  }

  Future<void> _writeAll() async {
    final values = <AresConfigValue>[];
    for (final f in fields) {
      if (!client.canWrite(f)) continue;
      final v = _parseField(f);
      if (v == null) return; // don't half-apply a set with a typo in it
      values.add(v);
    }
    await _writeAndVerify(values);
  }

  /// Writes each value, then (where the field can be read back) reads it and
  /// reports any that the device reports differently.
  Future<void> _writeAndVerify(List<AresConfigValue> values) async {
    final problems = <String>[];
    var verified = 0;
    for (final v in values) {
      final f = v.field;
      try {
        await client.writeConfig(v);
      } catch (e) {
        problems.add('${f.label}: write failed ($e)');
        continue;
      }
      // Show the canonical form of what was sent (e.g. `2.412G` → Hz).
      _setField(f, v.toEditString());
      if (!client.canRead(f)) continue;
      try {
        final back = await client.readConfig(f);
        if (back == v) {
          verified++;
        } else {
          problems.add('${f.label}: device reports ${back.toDisplayString()}');
        }
      } catch (e) {
        problems.add('${f.label}: read-back failed ($e)');
      }
    }
    if (problems.isNotEmpty) {
      _snack(problems.join('\n'));
    } else if (values.length > 1) {
      _snack('Wrote ${values.length} values, $verified verified');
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
                if (client.busy)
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
            const SizedBox(height: 16),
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

  Widget _configField(BuildContext context, AresFieldSpec f) {
    final writable = client.canWrite(f);
    final readable = client.canRead(f);
    final busy = client.busy;
    final device = client.deviceConfig[f];
    final deviceAt = client.deviceConfigAt[f];
    final written = client.lastWritten[f];
    final writtenAt = client.lastWrittenAt[f];

    final helper = <String>[];
    String? mismatch;
    if (device == null) {
      helper.add(readable ? 'Not read yet' : "Can't be read back");
    } else {
      helper.add('Device: ${device.toDisplayString()} at ${_hms(deviceAt!)}');
      if (written != null &&
          writtenAt != null &&
          !deviceAt.isBefore(writtenAt)) {
        if (device == written) {
          helper.add('verified');
        } else {
          mismatch =
              'Device reports ${device.toDisplayString()}, '
              'not the written ${written.toDisplayString()}';
        }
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
        errorText: mismatch,
        errorMaxLines: 3,
        border: const OutlineInputBorder(),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Read from device',
              icon: const Icon(Icons.download_outlined),
              onPressed: readable && !busy ? () => _readOne(f) : null,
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
