import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/firebase_service.dart';
import '../../core/net/wol.dart';
import '../power/nas_state_view.dart';

/// The network drive: how to reach it, whether Samba is up, and (later) the files cached on the
/// controller while the NAS sleeps.
class NasScreen extends StatefulWidget {
  const NasScreen({super.key, required this.firebase, required this.settings});
  final FirebaseService firebase;
  final AppSettings settings;

  @override
  State<NasScreen> createState() => _NasScreenState();
}

class _NasScreenState extends State<NasScreen> {
  bool? _sambaUp;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (!canUseSockets) return;
    setState(() => _checking = true);
    final up = await tcpReachable(widget.settings.nasIp, 445);
    if (mounted) {
      setState(() {
        _sambaUp = up;
        _checking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final fb = widget.firebase;
    final text = Theme.of(context).textTheme;
    final smb = 'smb://${s.nasIp}/${s.shareName}';
    final win = '\\\\${s.nasIp}\\${s.shareName}';
    return Scaffold(
      appBar: AppBar(title: const Text('NAS')),
      body: RefreshIndicator(
        onRefresh: _check,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (fb.configured)
              StreamBuilder<NasStatus>(
                stream: fb.nasStatus(),
                builder: (context, snap) => NasStateCard(status: snap.data, error: snap.error),
              ),
            Card(
              child: ListTile(
                leading: Icon(
                  _sambaUp == true ? Icons.folder_shared : Icons.folder_off,
                  color: _sambaUp == true ? Colors.green : null,
                ),
                title: Text(
                  !canUseSockets
                      ? 'Network drive (Samba)'
                      : _checking
                      ? 'Checking the network drive…'
                      : _sambaUp == true
                      ? 'Network drive is up'
                      : 'Network drive not reachable',
                ),
                subtitle: Text(
                  canUseSockets
                      ? '${s.nasIp}:445 – from outside the home, connect Tailscale first'
                      : 'The check needs the phone app (a browser can\'t test port 445).',
                ),
                trailing: canUseSockets ? IconButton(onPressed: _check, icon: const Icon(Icons.refresh)) : null,
              ),
            ),
            const SizedBox(height: 16),
            Text('Open the shared folder', style: text.titleMedium),
            const SizedBox(height: 4),
            _CopyRow(label: 'Mac / Linux / phone apps', value: smb),
            _CopyRow(label: 'Windows (File Explorer)', value: win),
            Text(
              'Sign in with your Samba user (Homeowner / Family). Phones: use a file manager that supports SMB '
              '(e.g. "Files" on iPhone → Connect to Server, or a SMB client on Android).',
              style: text.bodySmall,
            ),
            const Divider(height: 40),
            Text('Files while the NAS sleeps', style: text.titleMedium),
            const SizedBox(height: 4),
            const Card(
              child: ListTile(
                leading: Icon(Icons.sd_storage_outlined),
                title: Text('Coming soon'),
                subtitle: Text(
                  'Browse the folder tree and open recently used files from the controller\'s '
                  'microSD cache, without waking the NAS.',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CopyRow extends StatelessWidget {
  const _CopyRow({required this.label, required this.value});
  final String label, value;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: SelectableText(value),
    trailing: IconButton(
      tooltip: 'Copy',
      icon: const Icon(Icons.copy),
      onPressed: () {
        Clipboard.setData(ClipboardData(text: value));
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copied $value')));
      },
    ),
  );
}
