import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/files_api.dart';
import '../../core/firebase_service.dart';

/// "Turn the NAS off" through the NAS agent, without cutting off someone who is using it:
/// the agent lists what keeps the NAS busy (file transfers, Samba, SSH, someone at its screen). If it's busy, a family
/// member can't shut it down; the homeowner can, after confirming. The shutdown comes 60 s after the request (with
/// a notice on the NAS's screen) and can be cancelled until then.
class ShutdownCard extends StatefulWidget {
  const ShutdownCard({super.key, required this.firebase, required this.settings, required this.reportedNasIp});
  final FirebaseService firebase;
  final AppSettings settings;
  final String reportedNasIp;

  @override
  State<ShutdownCard> createState() => _ShutdownCardState();
}

class _ShutdownCardState extends State<ShutdownCard> {
  NasActivity? _activity;
  Object? _error;
  bool _busy = false;
  Timer? _poll, _tick;
  DateTime? _shutdownAt;

  FilesApi? _api;

  /// The agent at the first address that answers (home network first, then Tailscale); kept while it works.
  Future<FilesApi> _connect() async {
    final candidates = widget.settings.filesCandidates(widget.reportedNasIp);
    final current = _api;
    if (current != null && candidates.contains(current.baseUrl)) return current;
    final url = await firstReachableAgent(candidates);
    if (url == null) throw FilesApiException(503, 'The NAS agent did not answer (${candidates.join(' / ')})');
    _api?.close();
    return _api = FilesApi(url, widget.firebase.idToken);
  }

  void _disconnect() {
    _api?.close();
    _api = null;
  }

  FilesApi get api => _api ?? (throw const FilesApiException(503, 'The NAS agent is not reachable'));

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_shutdownAt != null && mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _tick?.cancel();
    _api?.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final a = await (await _connect()).activity();
      if (!mounted) return;
      setState(() {
        _activity = a;
        _error = null;
        _shutdownAt = a.shutdownInS == null ? null : DateTime.now().add(Duration(seconds: a.shutdownInS!));
      });
    } catch (e) {
      _disconnect(); // look for the agent again next time (the phone may have changed networks)
      if (!mounted) return;
      setState(() {
        _error = e;
        _activity = null;
        _shutdownAt = null;
      });
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _shutdown() async {
    final a = _activity;
    if (a == null) return;
    final homeowner = widget.firebase.isHomeowner;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(a.busy ? 'The NAS is in use' : 'Turn the NAS off?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (a.busy) ...[for (final r in a.reasons) Text('• $r'), const SizedBox(height: 12)],
            const Text('It shuts down in 60 seconds, with a notice on its screen. You can cancel until then.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: a.busy ? FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error) : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(a.busy ? 'Shut down anyway' : 'Shut down'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await api.shutdown(force: a.busy && homeowner);
      _snack('The NAS shuts down in 60 seconds');
    } on NasBusyException catch (e) {
      _snack('Not now – ${e.reasons.join('; ')}');
    } catch (e) {
      _snack('Could not shut down: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      _refresh();
    }
  }

  Future<void> _cancel() async {
    setState(() => _busy = true);
    try {
      await api.cancelShutdown();
      _snack('Shutdown cancelled');
    } catch (e) {
      _snack('Could not cancel: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final a = _activity;
    final homeowner = widget.firebase.isHomeowner;
    if (a == null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.power_off_outlined),
          title: const Text('Turn off: the NAS is not reachable'),
          subtitle: Text(
            _error == null
                ? 'Checking…'
                : 'Works while the NAS is on and this phone reaches it (home network, or the files address in '
                      'Settings).',
          ),
        ),
      );
    }
    final at = _shutdownAt;
    if (at != null) {
      final left = at.difference(DateTime.now()).inSeconds.clamp(0, 9999);
      return Card(
        color: Theme.of(context).colorScheme.errorContainer,
        child: ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: Text(left > 0 ? 'Shutting down in $left s' : 'Shutting down…'),
          subtitle: Text('Requested by ${a.shutdownBy}'),
          trailing: TextButton(onPressed: _busy ? null : _cancel, child: const Text('Cancel')),
        ),
      );
    }
    final blocked = a.busy && !homeowner;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  a.busy ? Icons.people_outline : Icons.check_circle_outline,
                  color: a.busy ? Colors.orange : Colors.green,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(a.busy ? 'In use' : 'Not in use – safe to turn off', style: text.titleSmall)),
              ],
            ),
            for (final r in a.reasons) Padding(padding: const EdgeInsets.only(left: 32, top: 2), child: Text('• $r')),
            if (a.lastError.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Last shutdown failed: ${a.lastError}', style: TextStyle(color: Colors.red.shade700)),
              ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: _busy || blocked ? null : _shutdown,
              icon: const Icon(Icons.power_off),
              label: Text(a.busy && homeowner ? 'Turn the NAS off anyway…' : 'Turn the NAS off'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            ),
            if (blocked)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Someone is using the NAS. Only the homeowner can turn it off now.', style: text.bodySmall),
              ),
          ],
        ),
      ),
    );
  }
}
