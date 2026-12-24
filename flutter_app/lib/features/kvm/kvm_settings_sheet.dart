import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import 'kvm_client.dart';

/// Bottom sheet with the video settings, calibration and control preferences.
/// Returns true if the user asked to start the 4-corner calibration.
Future<bool> showKvmSettingsSheet(BuildContext context, KvmClient client, AppSettings settings) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _KvmSettingsSheet(client: client, settings: settings),
  );
  return r ?? false;
}

String _sourceText(KvmClient c, AppSettings s) {
  final nas = c.nasScreen;
  final nasText = nas == null
      ? 'NAS screen service not reachable at ${c.nasHost}:${s.nasScreenPort} (NAS off, in the BIOS, booting, or '
            'NAS/screen_stream not installed).'
      : nas.ok
      ? 'NAS screen available: ${nas.width}×${nas.height}, ${nas.fps.toStringAsFixed(0)} FPS on the NAS.'
      : 'NAS screen service is up but not capturing${nas.error.isEmpty ? '' : ': ${nas.error}'}.';
  final now = c.source == VideoSource.nasScreen ? 'Showing the NAS screen.' : 'Showing the camera.';
  return switch (s.videoSource) {
    'camera' => 'Always the camera (works in the BIOS too). $nasText',
    'nas' => 'Always the NAS screen (black while the NAS is off or in the BIOS). $nasText',
    _ => 'The NAS screen while Linux runs, otherwise the camera. $now $nasText',
  };
}

/// What the board says about its connections, and the homeowner's "close them all" / "restart" buttons.
class _ConnectionsSection extends StatefulWidget {
  const _ConnectionsSection({required this.client});
  final KvmClient client;

  @override
  State<_ConnectionsSection> createState() => _ConnectionsSectionState();
}

class _ConnectionsSectionState extends State<_ConnectionsSection> {
  bool _busy = false;

  Future<void> _run(Future<String> Function() action) async {
    setState(() => _busy = true);
    final msg = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _confirmRestart() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restart the board?'),
        content: const Text(
          'The KVM and the controller are off for about 15 seconds. The NAS keeps running. '
          'Keys and mouse buttons held on the NAS are released.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Restart')),
        ],
      ),
    );
    if (ok ?? false) await _run(widget.client.restartBoard);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final text = Theme.of(context).textTheme;
    final open = c.status?.clients;
    final admin = c.controllerCommand != null;
    final lines = [
      if (!c.boardReachable) 'The board does not answer at ${c.host}.',
      if (open != null) 'Open on the board: ${open.$1} of 4 (port 80), ${open.$2} of 3 (port 81).',
      if (c.lastError != null && c.connection == KvmConnection.failed) 'Input connection: ${c.lastError}',
      if (c.videoError != null) 'Video: ${c.videoError}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Connections', style: text.titleMedium),
        const SizedBox(height: 4),
        Text(lines.isEmpty ? 'Connected.' : lines.join('\n'), style: text.bodyMedium),
        const SizedBox(height: 4),
        Text(
          'Phones and browser tabs that left the KVM open keep connections on the board, which has room for only '
          'a few. "Close all connections" drops all of them (this app reconnects by itself).'
          '${admin ? ' Both buttons go through the cloud, so they work even when the board does not answer here.' : ''}',
          style: text.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _busy || (!admin && !c.boardReachable) ? null : () => _run(c.closeAllConnections),
              icon: const Icon(Icons.link_off),
              label: const Text('Close all connections'),
            ),
            if (admin)
              OutlinedButton.icon(
                onPressed: _busy ? null : _confirmRestart,
                icon: const Icon(Icons.restart_alt),
                label: const Text('Restart the board'),
              ),
          ],
        ),
      ],
    );
  }
}

class _KvmSettingsSheet extends StatefulWidget {
  const _KvmSettingsSheet({required this.client, required this.settings});
  final KvmClient client;
  final AppSettings settings;

  @override
  State<_KvmSettingsSheet> createState() => _KvmSettingsSheetState();
}

class _KvmSettingsSheetState extends State<_KvmSettingsSheet> {
  double? _quality; // while the slider moves

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final s = widget.settings;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([c, s]),
      builder: (context, _) {
        final st = c.status;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          maxChildSize: 0.95,
          builder: (context, scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              _ConnectionsSection(client: c),
              const Divider(height: 32),
              Text('Calibration', style: text.titleMedium),
              const SizedBox(height: 4),
              Text(
                st == null
                    ? 'Board not reachable.'
                    : st.calibrated
                    ? 'Calibrated: taps are mapped onto the real screen.'
                    : st.calibrationStale
                    ? 'Made with other video settings (aspect ratio / mirror / flip) – calibrate again.'
                    : 'Not calibrated: the whole camera picture is treated as the screen.',
                style: text.bodyMedium,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: st == null ? null : () => Navigator.pop(context, true),
                    icon: const Icon(Icons.crop_free),
                    label: const Text('Calibrate (tap 4 corners)'),
                  ),
                  OutlinedButton(
                    onPressed: st?.calibrated ?? false ? () => c.clearCalibration() : null,
                    child: const Text('Clear'),
                  ),
                ],
              ),
              const Divider(height: 32),
              Text('Mouse', style: text.titleMedium),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, icon: Icon(Icons.touch_app), label: Text('Tap to click')),
                  ButtonSegment(value: true, icon: Icon(Icons.mouse_outlined), label: Text('Trackpad')),
                ],
                selected: {s.trackpadMode},
                onSelectionChanged: (v) => s.update((s) => s.trackpadMode = v.first),
              ),
              if (s.trackpadMode) ...[
                const SizedBox(height: 8),
                Text('Trackpad speed: ${s.trackpadSpeed.toStringAsFixed(1)}×'),
                Slider(
                  value: s.trackpadSpeed,
                  min: 0.5,
                  max: 4,
                  divisions: 7,
                  onChanged: (v) => s.update((s) => s.trackpadSpeed = v),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Send this device\'s physical keyboard'),
                subtitle: const Text('Laptop, tablet or Bluetooth keyboard: every key goes to the computer.'),
                value: s.captureHardwareKeyboard,
                onChanged: (v) => s.update((s) => s.captureHardwareKeyboard = v),
              ),
              const Divider(height: 32),
              Text('Video', style: text.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'auto', label: Text('Auto')),
                  ButtonSegment(value: 'camera', icon: Icon(Icons.videocam_outlined), label: Text('Camera')),
                  ButtonSegment(value: 'nas', icon: Icon(Icons.monitor), label: Text('NAS screen')),
                ],
                selected: {s.videoSource},
                onSelectionChanged: (v) => s.update((s) => s.videoSource = v.first),
              ),
              const SizedBox(height: 4),
              Text(_sourceText(c, s), style: text.bodySmall),
              if (!kIsWeb)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Continuous stream'),
                  subtitle: const Text('More FPS. Turn off on a slow connection (one frame at a time never lags).'),
                  value: s.videoStream,
                  onChanged: (v) => s.update((s) => s.videoStream = v),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Pause video'),
                subtitle: const Text('Keyboard and mouse keep working; saves mobile data.'),
                value: c.videoPaused,
                onChanged: c.setVideoPaused,
              ),
              if (st != null) ...[
                const SizedBox(height: 8),
                Text('Camera', style: text.titleSmall),
                DropdownButtonFormField<String>(
                  initialValue: st.res,
                  decoration: const InputDecoration(labelText: 'Resolution'),
                  items: [
                    for (final e in KvmStatus.resolutions.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value.label)),
                  ],
                  onChanged: (v) => c.setVideo(res: v),
                ),
                const SizedBox(height: 12),
                Text(
                  'JPEG quality: ${(_quality ?? st.quality.toDouble()).round()}  '
                  '(lower = sharper, bigger frames, fewer FPS)',
                ),
                Slider(
                  value: _quality ?? st.quality.toDouble(),
                  min: 4,
                  max: 63,
                  divisions: 59,
                  onChanged: (v) => setState(() => _quality = v),
                  onChangeEnd: (v) async {
                    await c.setVideo(quality: v.round());
                    if (mounted) setState(() => _quality = null);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Mirror (left ↔ right)'),
                  value: st.mirror,
                  onChanged: (v) => c.setVideo(mirror: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Flip (upside down)'),
                  value: st.flip,
                  onChanged: (v) => c.setVideo(flip: v),
                ),
                const SizedBox(height: 8),
                Text(
                  'Board: ${st.boardFps.toStringAsFixed(1)} FPS · ${st.kbPerFrame} KB/frame · '
                  'Wi-Fi ${st.rssi} dBm · firmware API ${st.api}',
                  style: text.bodySmall,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
