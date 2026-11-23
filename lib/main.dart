import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble/ares_permissions.dart';
import 'ble/ares_spec.dart';
import 'ui/device_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AresSpec? spec;
  Object? specError;
  try {
    spec = await loadBundledAresSpec();
  } catch (e) {
    specError = e;
  }
  runApp(RadioDebuggerApp(spec: spec, specError: specError));
}

class RadioDebuggerApp extends StatelessWidget {
  const RadioDebuggerApp({super.key, this.spec, this.specError});

  final AresSpec? spec;
  final Object? specError;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ares Debugger',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      ),
      home: spec != null
          ? ScanScreen(spec: spec!)
          : _SpecErrorScreen(error: specError),
    );
  }
}

/// Shown instead of the app when the bundled spec doesn't parse, so a typo
/// in assets/ares_spec.json is obvious rather than a blank or crashing app.
class _SpecErrorScreen extends StatelessWidget {
  const _SpecErrorScreen({required this.error});

  final Object? error;

  @override
  Widget build(BuildContext context) {
    final message = error is FormatException
        ? (error as FormatException).message
        : '$error';
    return Scaffold(
      appBar: AppBar(title: const Text('Ares Debugger')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Can't load $aresSpecAsset",
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            SelectableText(
              message,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
          ],
        ),
      ),
    );
  }
}

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key, required this.spec});

  final AresSpec spec;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  BluetoothAdapterState _adapterState = BluetoothAdapterState.unknown;
  List<ScanResult> _results = [];
  bool _scanning = false;
  bool _filterAresOnly = true;
  final List<StreamSubscription> _subs = [];

  @override
  void initState() {
    super.initState();
    _subs.add(
      FlutterBluePlus.adapterState.listen((s) {
        setState(() => _adapterState = s);
      }),
    );
    _subs.add(
      FlutterBluePlus.scanResults.listen((r) {
        setState(() => _results = r);
      }),
    );
    _subs.add(
      FlutterBluePlus.isScanning.listen((s) {
        setState(() => _scanning = s);
      }),
    );
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  Future<void> _toggleScan() async {
    if (_scanning) {
      await FlutterBluePlus.stopScan();
      return;
    }
    final granted = await requestBlePermissions();
    if (!granted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Bluetooth/location permissions are required to scan',
            ),
          ),
        );
      }
      return;
    }
    setState(() => _results = []);
    try {
      await FlutterBluePlus.startScan(
        withServices: _filterAresOnly ? [Guid(widget.spec.serviceUuid)] : [],
        timeout: const Duration(seconds: 15),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Scan failed: $e')));
      }
    }
  }

  Future<void> _openDevice(BluetoothDevice device) async {
    if (_scanning) await FlutterBluePlus.stopScan();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DeviceScreen(device: device, spec: widget.spec),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final adapterOn = _adapterState == BluetoothAdapterState.on;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ares Debugger'),
        actions: [
          const Center(child: Text('Ares only')),
          Switch(
            value: _filterAresOnly,
            onChanged: (v) => setState(() => _filterAresOnly = v),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          if (!adapterOn)
            MaterialBanner(
              content: Text('Bluetooth is ${_adapterState.name}'),
              backgroundColor: Colors.orange.shade100,
              actions: const [SizedBox.shrink()],
            ),
          Expanded(
            child: _results.isEmpty
                ? Center(
                    child: Text(
                      _scanning
                          ? 'Scanning…'
                          : 'No devices. Tap scan to start.',
                    ),
                  )
                : ListView.builder(
                    itemCount: _results.length,
                    itemBuilder: (context, i) {
                      final r = _results[i];
                      final name = deviceLabel(
                        r.device,
                        advName: r.advertisementData.advName,
                        fallback: '(unnamed)',
                      );
                      return ListTile(
                        leading: CircleAvatar(child: Text('${r.rssi}')),
                        title: Text(name),
                        subtitle: Text(r.device.remoteId.str),
                        trailing: r.advertisementData.connectable
                            ? const Icon(Icons.chevron_right)
                            : const Text('non-conn'),
                        onTap: r.advertisementData.connectable
                            ? () => _openDevice(r.device)
                            : null,
                      );
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: adapterOn ? _toggleScan : null,
        icon: Icon(_scanning ? Icons.stop : Icons.bluetooth_searching),
        label: Text(_scanning ? 'Stop' : 'Scan'),
      ),
    );
  }
}
