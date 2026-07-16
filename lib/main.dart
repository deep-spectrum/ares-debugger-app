import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble/ares_client.dart';
import 'ble/ares_image_transfer.dart';
import 'ble/ares_permissions.dart';
import 'ble/ares_protocol.dart';
import 'ui/image_viewer_screen.dart';
import 'ui/saved_images_screen.dart';

void main() {
  runApp(const RadioDebuggerApp());
}

/// Best display name for a device: platform name, then advertised name (if
/// provided), then [fallback].
String _deviceLabel(
  BluetoothDevice device, {
  String? advName,
  required String fallback,
}) {
  if (device.platformName.isNotEmpty) return device.platformName;
  if (advName != null && advName.isNotEmpty) return advName;
  return fallback;
}

class RadioDebuggerApp extends StatelessWidget {
  const RadioDebuggerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ares Debugger',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      ),
      home: const ScanScreen(),
    );
  }
}

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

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
        withServices: _filterAresOnly ? [AresProtocol.serviceUuid] : [],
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
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => DeviceScreen(device: device)));
  }

  @override
  Widget build(BuildContext context) {
    final adapterOn = _adapterState == BluetoothAdapterState.on;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ares Debugger'),
        actions: [
          IconButton(
            icon: const Icon(Icons.photo_library_outlined),
            tooltip: 'Saved images',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SavedImagesScreen()),
            ),
          ),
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
                      final name = _deviceLabel(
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

class DeviceScreen extends StatefulWidget {
  const DeviceScreen({super.key, required this.device});

  final BluetoothDevice device;

  @override
  State<DeviceScreen> createState() => _DeviceScreenState();
}

class _DeviceScreenState extends State<DeviceScreen> {
  late final AresClient _client;

  @override
  void initState() {
    super.initState();
    _client = AresClient(widget.device);
    _client.connectAndListen();
  }

  @override
  void dispose() {
    _client.disconnect();
    _client.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _deviceLabel(
      widget.device,
      fallback: widget.device.remoteId.str,
    );
    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Scoped builders so a packet indication doesn't rebuild the
          // status card and vice versa.
          ListenableBuilder(
            listenable: _client,
            builder: (context, _) => _StatusCard(client: _client),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _client.transfer,
              builder: (context, _) {
                final t = _client.transfer;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _TransferCard(transfer: t),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Text(
                        'Packet log',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    Expanded(child: _PacketLog(packets: t.packets)),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.client});

  final AresClient client;

  @override
  Widget build(BuildContext context) {
    final connected =
        client.connectionState == BluetoothConnectionState.connected;
    return Card(
      margin: const EdgeInsets.all(8),
      child: ListTile(
        leading: Icon(
          connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
          color: connected ? Colors.green : Colors.grey,
        ),
        title: Text(client.status),
        subtitle: (client.mtu != null || client.lastSaved != null)
            ? Text(
                [
                  if (client.mtu != null) 'MTU: ${client.mtu}',
                  if (client.lastSaved != null) 'Saved: ${client.lastSaved}',
                ].join('\n'),
              )
            : null,
        isThreeLine: client.mtu != null && client.lastSaved != null,
      ),
    );
  }
}

class _TransferCard extends StatelessWidget {
  const _TransferCard({required this.transfer});

  final AresImageTransfer transfer;

  @override
  Widget build(BuildContext context) {
    final expected = transfer.expectedChunks;
    final progress = expected != null && expected > 0
        ? transfer.receivedChunks / expected
        : null;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Image transfer: ${transfer.state.name} — '
              '${transfer.receivedChunks}'
              '${expected != null ? '/$expected' : ''} chunks, '
              '${transfer.receivedBytes} bytes',
            ),
            if (transfer.state == TransferState.receiving) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: progress),
            ],
            if (transfer.completedImage != null) ...[
              const SizedBox(height: 8),
              InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        ImageViewerScreen(imageBytes: transfer.completedImage!),
                  ),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: Image.memory(
                    transfer.completedImage!,
                    errorBuilder: (context, e, _) => Text(
                      'Received ${transfer.completedImage!.length} bytes, '
                      'but could not decode as an image: $e',
                    ),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'Tap image to zoom / share',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PacketLog extends StatelessWidget {
  const _PacketLog({required this.packets});

  final List<AresPacket> packets;

  @override
  Widget build(BuildContext context) {
    if (packets.isEmpty) {
      return const Center(child: Text('No packets yet'));
    }
    return ListView.builder(
      reverse: true,
      itemCount: packets.length,
      itemBuilder: (context, i) {
        final p = packets[packets.length - 1 - i];
        final ts = p.timestamp.toIso8601String().substring(11, 23);
        return ListTile(
          dense: true,
          leading: Text(ts, style: const TextStyle(fontSize: 11)),
          title: Text('${p.characteristic} · ${p.data.length} B'),
          subtitle: Text(
            p.hexPreview,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
          ),
        );
      },
    );
  }
}
