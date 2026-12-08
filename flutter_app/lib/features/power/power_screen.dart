import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/firebase_service.dart';
import '../../core/net/wol.dart';
import '../kvm/kvm_client.dart';
import 'nas_state_view.dart';
import 'shutdown_card.dart';

/// Turning the NAS on (three ways) and off (safely, through the NAS agent: see shutdown_card.dart).
/// On: three ways, from the most to the least general:
///  1. Through Firebase (from anywhere): the app writes /nas/command, the controller (the S3, always on at home)
///     sends the Wake-on-LAN packet and reports the NAS state back in /nas/status.
///  2. Through the controller directly (home network or Tailscale): POST /nas/wake on the board.
///  3. From this phone itself (home network only, phone app only): the phone sends the packet.
class PowerScreen extends StatefulWidget {
  const PowerScreen({super.key, required this.firebase, required this.settings, required this.kvm});
  final FirebaseService firebase;
  final AppSettings settings;
  final KvmClient kvm;

  @override
  State<PowerScreen> createState() => _PowerScreenState();
}

class _PowerScreenState extends State<PowerScreen> {
  bool _busy = false;
  NasStatus? _local; // the NAS state as the controller reports it on the local network
  bool _localChecked = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refreshLocal();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refreshLocal());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refreshLocal() async {
    final s = await widget.kvm.controllerNasStatus();
    if (mounted) {
      setState(() {
        _local = s;
        _localChecked = true;
      });
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _wakeFirebase() async {
    setState(() => _busy = true);
    try {
      await widget.firebase.wakeNas();
      _snack('Wake request sent – the controller will turn the NAS on');
    } catch (e) {
      _snack('Could not send: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _wakeController() async {
    setState(() => _busy = true);
    final r = await widget.kvm.wakeViaController();
    if (mounted) setState(() => _busy = false);
    _snack(switch (r) {
      'sent' => 'The controller sent the Wake-on-LAN packet',
      'already_on' => 'The NAS is already on',
      'unreachable' => 'Controller not reachable at ${widget.kvm.host} (same network / Tailscale?)',
      _ => 'The controller could not send the packet',
    });
    _refreshLocal();
  }

  Future<void> _wakePhone() async {
    final mac = parseMac(widget.settings.nasMac);
    if (mac == null) {
      _snack('Set the NAS MAC address in Settings first');
      return;
    }
    try {
      await sendUdpBroadcast(magicPacket(mac), widget.settings.broadcastAddress);
      _snack('Magic packet sent to ${widget.settings.nasMac}');
    } catch (e) {
      _snack('$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final fb = widget.firebase;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Power')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ---- 1. Firebase: from anywhere ----
          Text('From anywhere (through the cloud)', style: text.titleMedium),
          const SizedBox(height: 8),
          if (!fb.configured)
            const Card(
              child: ListTile(leading: Icon(Icons.cloud_off), title: Text('Firebase is not connected in this build.')),
            )
          else ...[
            StreamBuilder<NasStatus>(
              stream: fb.nasStatus(),
              builder: (context, snap) {
                final st = snap.data;
                // Trust the state only while the controller keeps writing it; otherwise it may be stale.
                final fresh = st != null && !st.controllerOffline;
                final on = fresh && (st.state == NasState.ready || st.state == NasState.shuttingDown);
                final waking = fresh && st.state == NasState.waking;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NasStateCard(status: st, error: snap.error),
                    if (!on) ...[
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: _busy || waking || !fb.isApproved ? null : _wakeFirebase,
                        icon: const Icon(Icons.power_settings_new),
                        label: Text(waking ? 'Turning on…' : 'Turn the NAS on'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      ),
                    ],
                  ],
                );
              },
            ),
            StreamBuilder<LogEntry?>(
              stream: fb.lastCommand(),
              builder: (context, snap) {
                final e = snap.data;
                if (e == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'Last command: ${e.event}${e.at != null ? ' · ${formatTime(e.at!)}' : ''}',
                    style: text.bodySmall,
                  ),
                );
              },
            ),
          ],
          const Divider(height: 36),

          // ---- Turning it off: through the NAS agent ----
          Text('Turn off (safely)', style: text.titleMedium),
          const SizedBox(height: 8),
          if (fb.configured)
            StreamBuilder<NasStatus>(
              stream: fb.nasStatus(),
              builder: (context, snap) {
                final st = snap.data;
                final off = st != null && !st.controllerOffline &&
                    (st.state == NasState.off || st.state == NasState.waking);
                if (off) {
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.power_off),
                      title: Text(st.state == NasState.waking ? 'The NAS is turning on…' : 'The NAS is already off.'),
                    ),
                  );
                }
                return ShutdownCard(firebase: fb, settings: widget.settings, reportedNasIp: st?.ip ?? '');
              },
            )
          else
            const Card(child: ListTile(leading: Icon(Icons.cloud_off), title: Text('Needs a signed-in account.'))),
          const Divider(height: 36),

          // ---- 2. The controller on the local network ----
          Text('Through the controller (home network or Tailscale)', style: text.titleMedium),
          const SizedBox(height: 8),
          if (!_localChecked)
            const LinearProgressIndicator()
          else if (_local == null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.portable_wifi_off),
                title: Text('Controller not reachable at ${widget.kvm.host}'),
                subtitle: const Text(
                  'Works when this device is on the home network (or Tailscale) and the app is not the '
                  'https web version.',
                ),
              ),
            )
          else
            NasStateCard(status: _local),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _busy || _local == null ? null : _wakeController,
            icon: const Icon(Icons.router_outlined),
            label: const Text('Wake through the controller'),
          ),
          const Divider(height: 36),

          // ---- 3. This phone ----
          Text('From this phone (home network)', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            canUseSockets
                ? 'Sends the magic packet straight to '
                      '${widget.settings.nasMac.isEmpty ? '(MAC not set in Settings)' : widget.settings.nasMac}.'
                : 'Not possible from a web browser – use the phone app.',
            style: text.bodyMedium,
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: canUseSockets ? _wakePhone : null,
            icon: const Icon(Icons.wifi_tethering),
            label: const Text('Send magic packet from this phone'),
          ),
        ],
      ),
    );
  }
}
