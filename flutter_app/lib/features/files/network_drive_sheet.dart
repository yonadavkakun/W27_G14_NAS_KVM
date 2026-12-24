import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/net/wol.dart';

/// The shared folder (Samba) for computers: its address on the home network (faster) and through Tailscale (away
/// from home), each ready to copy, with which one to use when, and whether the network drive answers. From Files.
Future<void> showNetworkDriveSheet(BuildContext context, AppSettings settings, String reportedNasIp) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _NetworkDriveSheet(
      candidates: networkDriveCandidates(settings, reportedNasIp),
      share: settings.shareName.trim(),
    ),
  );
}

/// Where the network drive may be, best first: the NAS's address on the home network (the one the controller
/// reports, which follows the NAS when the network changes; else the NAS IP setting), then its Tailscale address
/// (the files address in the settings if it is a Tailscale one, else the NAS's known one).
List<String> networkDriveCandidates(AppSettings settings, String reportedNasIp) {
  final reported = reportedNasIp.trim() == '0.0.0.0' ? '' : reportedNasIp.trim();
  final home = reported.isNotEmpty ? reported : settings.nasIp.trim();
  final custom = Uri.tryParse(settings.filesUrl.trim())?.host ?? '';
  final tailscale = isTailscaleHost(custom) ? custom : Uri.parse(AppSettings.thinkCentreFilesUrl).host;
  return [home, if (tailscale != home) tailscale];
}

/// The first of [candidates] where [answers] is true (all are asked at once), or null if none answers.
Future<String?> firstAnswering(List<String> candidates, Future<bool> Function(String host) answers) async {
  final checks = [for (final c in candidates) answers(c)];
  for (var i = 0; i < candidates.length; i++) {
    if (await checks[i]) return candidates[i];
  }
  return null;
}

/// 100.64.0.0/10 (Tailscale's addresses) or a MagicDNS name.
bool isTailscaleHost(String host) {
  if (host.endsWith('.ts.net')) return true;
  final p = host.split('.').map(int.tryParse).toList();
  return p.length == 4 && p[0] == 100 && p[1] != null && p[1]! >= 64 && p[1]! < 128;
}

class _NetworkDriveSheet extends StatefulWidget {
  const _NetworkDriveSheet({required this.candidates, required this.share});
  final List<String> candidates;
  final String share;

  @override
  State<_NetworkDriveSheet> createState() => _NetworkDriveSheetState();
}

class _NetworkDriveSheetState extends State<_NetworkDriveSheet> {
  bool _checking = false;

  /// Whether the network drive answers at any of the addresses (null = not checked).
  bool? _up;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (!canUseSockets) return;
    setState(() => _checking = true);
    final found = await firstAnswering(widget.candidates, (h) => tcpReachable(h, 445));
    if (mounted) {
      setState(() {
        _up = found != null;
        _checking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final home = widget.candidates.first;
    final tailscale = widget.candidates.length > 1 ? widget.candidates[1] : null;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Connect from a computer (Samba)', style: text.titleMedium),
            if (canUseSockets)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: _checking
                    ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(
                        _up == true ? Icons.folder_shared : Icons.folder_off,
                        color: _up == true ? Colors.green : null,
                      ),
                title: Text(
                  _checking
                      ? 'Looking for the network drive…'
                      : _up == true
                      ? 'Network drive is up'
                      : 'Network drive not reachable – is the NAS on?',
                ),
                trailing: _checking
                    ? null
                    : IconButton(tooltip: 'Check again', onPressed: _check, icon: const Icon(Icons.refresh)),
              ),
            Card(
              margin: const EdgeInsets.symmetric(vertical: 8),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'Which address?\n'
                  '• The computer is on the home network: use the home network address – it is faster.\n'
                  '• The computer is away from home, connected to the tailnet (Tailscale on): use the Tailscale address.',
                  style: text.bodyMedium,
                ),
              ),
            ),
            _address('On the home network (faster)', home),
            if (tailscale != null) _address('Away from home, through Tailscale', tailscale),
            const SizedBox(height: 4),
            Text(
              'Sign in with your Samba user (Homeowner / Family). Phones: a file manager that supports SMB '
              '(e.g. "Files" on iPhone → Connect to Server).',
              style: text.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _address(String label, String host) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text('$label: $host', style: Theme.of(context).textTheme.titleSmall),
      ),
      _CopyRow(label: 'Mac / Linux (Finder: ⌘K)', value: 'smb://$host/${widget.share}'),
      _CopyRow(label: 'Windows (File Explorer)', value: '\\\\$host\\${widget.share}'),
    ],
  );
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
