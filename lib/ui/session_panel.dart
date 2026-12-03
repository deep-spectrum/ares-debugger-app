import 'package:flutter/material.dart';

import '../ble/ares_client.dart';
import '../ble/ares_session.dart';

/// The Session tab: neighbor readiness, then the measurement-session control
/// plane (request a session with Start, follow it through live → ended).
class SessionPanel extends StatefulWidget {
  const SessionPanel({super.key, required this.client});

  final AresClient client;

  @override
  State<SessionPanel> createState() => _SessionPanelState();
}

class _SessionPanelState extends State<SessionPanel>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _delayCtrl = TextEditingController(text: '5');

  AresClient get client => widget.client;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _delayCtrl.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _start() async {
    final type = client.spec.start?.type;
    if (type == null) return; // the button is disabled without Start
    final n = int.tryParse(_delayCtrl.text.trim());
    if (n == null || n < 0 || !type.fitsInt(n)) {
      _snack(
        'Start delay must be 0 or more whole seconds that fit in '
        "Start's ${type.name}",
      );
      return;
    }
    try {
      await client.startSession(n);
    } catch (e) {
      _snack('Start session failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        if (!client.discovered) {
          return Center(child: Text(client.status));
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
          children: [_neighborsCard(context), _sessionCard(context)],
        );
      },
    );
  }

  Widget _sessionCard(BuildContext context) {
    final s = client.session;
    final textTheme = Theme.of(context).textTheme;
    final canStart = client.hasStart && !s.active && !client.busy;

    final timeline = <String>[
      if (s.requestedAt != null)
        'Start sent ${_hms(s.requestedAt!)}, '
            'begins in ${s.requestedDelaySeconds} s '
            '(≈ ${_hms(s.expectedStart!)})',
      if (s.liveAt != null) 'Live since ${_hms(s.liveAt!)}',
      if (s.phase == AresSessionPhase.live) ?_expectedEnd(s),
      if (s.endedAt != null)
        'Ended ${_hms(s.endedAt!)}'
            '${s.endReason != null ? ': ${s.endReason}' : ''}',
    ];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text('Session', style: textTheme.titleMedium),
                const Spacer(),
                _phaseChip(s.phase),
              ],
            ),
            if (timeline.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final line in timeline) Text(line),
            ],
            if (s.phase == AresSessionPhase.requested) ...[
              const SizedBox(height: 4),
              Text(
                'Waiting for the device to signal that the session is live. '
                "That signalling isn't defined in the spec yet, so this "
                'stays here until it is; Clear to start over.',
                style: textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            Text(
              client.hasStart
                  ? 'Start delay in seconds. Check that every neighbor is '
                        'ready first.'
                  : 'Start characteristic not available on this device.',
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _delayCtrl,
                    enabled: !s.active,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Start in (s)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: canStart ? _start : null,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Start session'),
                ),
              ],
            ),
            if (s.phase != AresSessionPhase.idle)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: client.clearSession,
                  child: const Text('Clear'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Expected end of a live session, if the device has reported the spec
  /// field keyed `duration` (seconds).
  String? _expectedEnd(AresSession s) {
    final field = client.spec.field('duration');
    final seconds = field == null ? null : client.deviceConfig[field]?.value;
    final live = s.liveAt;
    if (live == null || seconds is! num) return null;
    final end = live.add(Duration(milliseconds: (seconds * 1000).round()));
    return 'Expected to end ≈ ${_hms(end)} (Duration $seconds s)';
  }

  Widget _phaseChip(AresSessionPhase phase) {
    final (label, icon, color) = switch (phase) {
      AresSessionPhase.idle => ('Idle', Icons.radio_button_unchecked, null),
      AresSessionPhase.requested => (
        'Start sent',
        Icons.hourglass_top,
        Colors.orange.shade100,
      ),
      AresSessionPhase.live => (
        'Live',
        Icons.fiber_manual_record,
        Colors.green.shade100,
      ),
      AresSessionPhase.ended => (
        'Ended',
        Icons.stop_circle_outlined,
        Colors.blueGrey.shade100,
      ),
    };
    return Chip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      backgroundColor: color,
    );
  }

  Widget _neighborsCard(BuildContext context) {
    final n = client.neighbors;
    final at = client.neighborsUpdatedAt;
    final Widget body;
    if (!client.hasNeighbors) {
      body = const Text(
        'Neighbor Update notifications not available on this device.',
      );
    } else if (n == null) {
      body = const Text('Waiting for the first Neighbor Update…');
    } else if (n.neighbors.isEmpty) {
      body = const Text('Device reports no neighbors.');
    } else {
      body = Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final nb in n.neighbors)
            Chip(
              avatar: Icon(
                nb.ready ? Icons.check_circle : Icons.hourglass_empty,
                size: 18,
                color: nb.ready ? Colors.green : Colors.grey,
              ),
              label: Text(
                nb.readyFlag > 1
                    ? '${nb.id} (flag ${nb.readyFlag})'
                    : '${nb.id}',
              ),
            ),
        ],
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Neighbors',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                if (n != null)
                  Chip(
                    label: Text('${n.readyCount}/${n.neighbors.length} ready'),
                    backgroundColor: n.allReady
                        ? Colors.green.shade100
                        : Colors.orange.shade100,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            body,
            if (n != null && at != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Updated ${_hms(at)}'
                  '${n.trailingBytes > 0 ? ' · ${n.trailingBytes} unexpected trailing bytes' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _hms(DateTime t) => t.toIso8601String().substring(11, 19);
