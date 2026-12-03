import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ble/ares_client.dart';
import '../ble/ares_packet_log.dart';
import '../ble/ares_spec.dart';
import 'config_panel.dart';
import 'session_panel.dart';

/// Best display name for a device: platform name, then advertised name (if
/// provided), then [fallback].
String deviceLabel(
  BluetoothDevice device, {
  String? advName,
  required String fallback,
}) {
  if (device.platformName.isNotEmpty) return device.platformName;
  if (advName != null && advName.isNotEmpty) return advName;
  return fallback;
}

/// Connected-device screen: connection status on top, then three tabs —
/// Configure (the five settings), Session (neighbors + session control),
/// Log (raw packets in both directions).
class DeviceScreen extends StatefulWidget {
  const DeviceScreen({super.key, required this.device, required this.spec});

  final BluetoothDevice device;
  final AresSpec spec;

  @override
  State<DeviceScreen> createState() => _DeviceScreenState();
}

class _DeviceScreenState extends State<DeviceScreen> {
  late final AresClient _client;

  @override
  void initState() {
    super.initState();
    _client = AresClient(widget.device, widget.spec);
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
    final name = deviceLabel(
      widget.device,
      fallback: widget.device.remoteId.str,
    );
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(name),
          bottom: const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.tune), text: 'Configure'),
              Tab(icon: Icon(Icons.play_circle_outline), text: 'Session'),
              Tab(icon: Icon(Icons.receipt_long_outlined), text: 'Log'),
            ],
          ),
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListenableBuilder(
              listenable: _client,
              builder: (context, _) => _StatusCard(client: _client),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  ConfigPanel(client: _client),
                  SessionPanel(client: _client),
                  _LogTab(log: _client.log),
                ],
              ),
            ),
          ],
        ),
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
    final lines = <String>[
      if (client.mtu != null) 'MTU ${client.mtu}',
      if (client.discovered) client.featureSummary,
      ...client.setupWarnings.map((w) => '⚠ $w'),
      if (client.unknownCharacteristics.isNotEmpty)
        'Unknown characteristics: ${client.unknownCharacteristics.join(', ')}',
      if (client.lastError != null) 'Last error: ${client.lastError}',
    ];
    return Card(
      margin: const EdgeInsets.all(8),
      child: ListTile(
        leading: Icon(
          connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
          color: connected ? Colors.green : Colors.grey,
        ),
        title: Text(client.status),
        subtitle: lines.isEmpty ? null : Text(lines.join('\n')),
        isThreeLine: lines.length > 1,
      ),
    );
  }
}

class _LogTab extends StatelessWidget {
  const _LogTab({required this.log});

  final AresPacketLog log;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
            child: Row(
              children: [
                Text(
                  '${log.packets.length} packets',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: log.packets.isEmpty ? null : () => _copy(context),
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy'),
                ),
                TextButton.icon(
                  onPressed: log.packets.isEmpty ? null : log.clear,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Clear'),
                ),
              ],
            ),
          ),
          Expanded(child: _PacketList(packets: log.packets)),
        ],
      ),
    );
  }

  /// Copies the full log (untruncated hex) so it can be pasted elsewhere.
  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final count = log.packets.length;
    await Clipboard.setData(ClipboardData(text: log.toText()));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Copied $count packets')));
  }
}

class _PacketList extends StatelessWidget {
  const _PacketList({required this.packets});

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
        return ListTile(
          dense: true,
          leading: Text(p.time, style: const TextStyle(fontSize: 11)),
          title: Text('${p.arrow} ${p.characteristic} · ${p.data.length} B'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.hexPreview,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
              if (p.note != null)
                Text(p.note!, style: const TextStyle(fontSize: 11)),
            ],
          ),
          isThreeLine: p.note != null,
        );
      },
    );
  }
}
