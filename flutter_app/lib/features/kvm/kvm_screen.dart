import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import 'hid.dart';
import 'keyboard_panel.dart';
import 'kvm_client.dart';
import 'kvm_settings_sheet.dart';
import 'video_surface.dart';

/// Remote control of the NAS computer: its screen (camera), mouse and keyboard.
class KvmScreen extends StatefulWidget {
  const KvmScreen({super.key, required this.client, required this.settings, required this.fullscreen});
  final KvmClient client;
  final AppSettings settings;
  final ValueNotifier<bool> fullscreen;

  @override
  State<KvmScreen> createState() => _KvmScreenState();
}

class _KvmScreenState extends State<KvmScreen> {
  final _keyboardFocus = FocusNode(debugLabel: 'kvm-hardware-keyboard');
  final _typingFocus = FocusNode(debugLabel: 'kvm-typing');
  final _transform = TransformationController();
  final _physicalDown = <int>{};
  StreamSubscription<String>? _eventsSub;
  late final AppLifecycleListener _lifecycle;

  bool _keyboardOpen = false;
  bool _zoomMode = false;
  int _tapButton = MouseButton.left;
  bool _calibrating = false;
  final _calPoints = <(int, int)>[];

  KvmClient get c => widget.client;
  AppSettings get s => widget.settings;

  static const _cornerNames = ['TOP-LEFT', 'TOP-RIGHT', 'BOTTOM-RIGHT', 'BOTTOM-LEFT'];

  @override
  void initState() {
    super.initState();
    c.start();
    _eventsSub = c.events.listen((m) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 3)));
    });
    _keyboardFocus.addListener(() {
      if (!_keyboardFocus.hasFocus) _releasePhysical();
    });
    // In the background the app gives up control, so it never blocks the others; back in front it reconnects
    _lifecycle = AppLifecycleListener(onHide: c.appHidden, onShow: c.appShown);
  }

  @override
  void dispose() {
    _releasePhysical();
    _eventsSub?.cancel();
    _lifecycle.dispose();
    c.forceCamera = false;
    c.stop();
    _keyboardFocus.dispose();
    _typingFocus.dispose();
    _transform.dispose();
    widget.fullscreen.value = false;
    super.dispose();
  }

  // ---------- physical keyboard pass-through ----------
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!s.captureHardwareKeyboard || _typingFocus.hasFocus) return KeyEventResult.ignored;
    final usage = Hid.fromPhysicalKey(e.physicalKey);
    if (usage == null) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      _physicalDown.add(usage);
      c.rawKeyDown(usage);
    } else if (e is KeyUpEvent) {
      _physicalDown.remove(usage);
      c.rawKeyUp(usage);
    }
    return KeyEventResult.handled; // repeats too: the computer auto-repeats held keys itself
  }

  void _releasePhysical() {
    for (final u in _physicalDown) {
      c.rawKeyUp(u);
    }
    _physicalDown.clear();
  }

  // ---------- calibration ----------
  void _startCalibration() {
    c.forceCamera = true; // the corners are tapped on the camera picture, even when the NAS screen is available
    _transform.value = Matrix4.identity();
    setState(() {
      _calibrating = true;
      _zoomMode = false;
      _calPoints.clear();
    });
  }

  Future<void> _addCalibrationPoint(int x, int y) async {
    HapticFeedback.selectionClick();
    setState(() => _calPoints.add((x, y)));
    if (_calPoints.length < 4) return;
    final ok = await c.calibrate(List.of(_calPoints));
    if (!mounted) return;
    c.forceCamera = false;
    setState(() {
      _calibrating = false;
      _calPoints.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Calibrated – taps now land on the real screen' : 'Calibration failed – try again')),
    );
  }

  Future<void> _openSettings() async {
    final calibrate = await showKvmSettingsSheet(context, c, s);
    if (calibrate) _startCalibration();
  }

  void _showHelp() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Controls'),
      content: const SingleChildScrollView(
        child: Text(
          'TAP TO CLICK mode\n'
          '• Tap – click where you tap (button chosen below the video)\n'
          '• Two quick taps – double click\n'
          '• Long press – right click\n'
          '• Long press, then drag – drag (select text, move windows)\n'
          '• Swipe with one finger – move the pointer without clicking\n'
          '• Two fingers – scroll (up/down and sideways)\n\n'
          'TRACKPAD mode – a real mouse; doesn\'t need the camera picture or the calibration\n'
          '• Slide one finger anywhere on the screen – move the pointer\n'
          '• Tap – click · Two-finger tap – right click\n'
          '• Long press, then drag – drag · Two fingers – scroll\n\n'
          'ZOOM button – pinch and pan the picture to read small text; taps still click.\n\n'
          'KEYBOARD\n'
          '• Ctrl / Shift / Alt / Win / AltGr: tap = for the next key or click only; '
          'long press = held down (lock icon) until tapped again\n'
          '• Keys stay pressed while your finger is on them – hold an arrow to repeat\n'
          '• System tab: Ctrl+Alt+Del, Linux consoles, and Magic SysRq to reboot a frozen Linux safely\n'
          '• On a laptop/tablet keyboard, just type: every key is sent (turn off in settings)\n\n'
          'If anything seems stuck, press "Release all" (hand icon).',
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, s, widget.fullscreen]),
      builder: (context, _) {
        final full = widget.fullscreen.value;
        final body = Focus(
          focusNode: _keyboardFocus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Column(
            children: [
              if (!_calibrating && (c.status?.calibrationStale ?? false)) _staleBanner(),
              if (_calibrating) _calibrationBanner(),
              if (_noControl)
                Expanded(child: _noControlView())
              else
                Expanded(
                  child: Listener(
                    // touching the video gives the physical keyboard back to the pass-through
                    // (unless the phone's keyboard is in use)
                    onPointerDown: (_) {
                      if (!_typingFocus.hasFocus) _keyboardFocus.requestFocus();
                    },
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: VideoSurface(
                            client: c,
                            trackpad: s.trackpadMode,
                            trackpadSpeed: s.trackpadSpeed,
                            zoomMode: _zoomMode,
                            tapButton: _tapButton,
                            calibrating: _calibrating,
                            calibrationPoints: List.unmodifiable(_calPoints),
                            onCalibrationPoint: _addCalibrationPoint,
                            transform: _transform,
                          ),
                        ),
                        if (full)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: SafeArea(
                              child: IconButton.filledTonal(
                                tooltip: 'Exit full screen',
                                onPressed: () => _setFullscreen(false),
                                icon: const Icon(Icons.fullscreen_exit),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              if (!_noControl) _mouseBar(),
              if (_keyboardOpen && !_noControl) KeyboardPanel(client: c, typingFocus: _typingFocus),
            ],
          ),
        );
        if (full) return Scaffold(backgroundColor: Colors.black, body: body);
        return Scaffold(
          appBar: AppBar(
            title: const Text('KVM'),
            actions: [
              _ConnectionChip(client: c),
              if (c.connection == KvmConnection.connected || c.connection == KvmConnection.connecting)
                IconButton(
                  tooltip: 'Disconnect – let someone else use the KVM',
                  onPressed: c.disconnect,
                  icon: const Icon(Icons.link_off),
                ),
              IconButton(tooltip: 'Help', onPressed: _showHelp, icon: const Icon(Icons.help_outline)),
              IconButton(tooltip: 'Video, calibration, mouse', onPressed: _openSettings, icon: const Icon(Icons.tune)),
              IconButton(
                tooltip: 'Full screen',
                onPressed: () => _setFullscreen(true),
                icon: const Icon(Icons.fullscreen),
              ),
            ],
          ),
          body: body,
        );
      },
    );
  }

  /// Not in control: someone else is, they took over, or we disconnected.
  bool get _noControl => switch (c.connection) {
    KvmConnection.busy || KvmConnection.takenOver || KvmConnection.disconnected => true,
    _ => false,
  };

  Widget _noControlView() {
    final text = Theme.of(context).textTheme;
    String ago(int s) => s < 60 ? '$s s' : '${s ~/ 60} min';
    final (icon, title, body) = switch (c.connection) {
      KvmConnection.busy => (
        Icons.lock_outline,
        '${c.controllerName ?? 'Someone'} is using the KVM',
        'Only one person can control the computer at a time. '
            'Their last input was ${ago(c.controllerIdleS)} ago; after 5 minutes without input you can connect '
            'without taking over.',
      ),
      KvmConnection.takenOver => (
        Icons.swap_horiz,
        '${c.takenBy ?? 'Someone'} took over the KVM',
        'Your keys and mouse buttons were released on the computer.',
      ),
      _ => (Icons.link_off, 'Disconnected', 'Someone else can use the KVM now.'),
    };
    final canTakeOver = c.connection != KvmConnection.disconnected;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 56),
              const SizedBox(height: 12),
              Text(title, style: text.titleLarge, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(body, style: text.bodyMedium, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => c.connect(),
                    icon: const Icon(Icons.link),
                    label: Text(canTakeOver ? 'Try again' : 'Connect'),
                  ),
                  if (canTakeOver)
                    OutlinedButton.icon(
                      onPressed: _confirmTakeOver,
                      icon: const Icon(Icons.swap_horiz),
                      label: const Text('Take over'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmTakeOver() async {
    final who = c.controllerName ?? c.takenBy ?? 'the other user';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Take over the KVM?'),
        content: Text(
          '$who will be disconnected in the middle of their work. Their held keys and mouse buttons '
          'are released.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Take over')),
        ],
      ),
    );
    if (ok ?? false) c.connect(force: true);
  }

  void _setFullscreen(bool on) {
    widget.fullscreen.value = on;
    SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  Widget _staleBanner() => MaterialBanner(
    content: const Text('The calibration was made with other video settings – clicks may miss.'),
    actions: [TextButton(onPressed: _startCalibration, child: const Text('Calibrate'))],
  );

  Widget _calibrationBanner() => MaterialBanner(
    leading: const Icon(Icons.crop_free),
    content: Text(
      'Tap the ${_cornerNames[_calPoints.length]} corner of the monitor\'s screen '
      '(${_calPoints.length + 1}/4). Zoom in first if it helps.',
    ),
    actions: [
      TextButton(
        onPressed: () => setState(() => _zoomMode = !_zoomMode),
        child: Text(_zoomMode ? 'Done zooming' : 'Zoom'),
      ),
      TextButton(
        onPressed: () {
          c.forceCamera = false;
          setState(() {
            _calibrating = false;
            _calPoints.clear();
          });
        },
        child: const Text('Cancel'),
      ),
    ],
  );

  Widget _mouseBar() {
    final scheme = Theme.of(context).colorScheme;
    Widget wheel(IconData icon, String tip, int v, int h) => IconButton(
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      onPressed: () => c.wheel(v, h),
      icon: Icon(icon),
    );
    return Material(
      color: scheme.surfaceContainer,
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    segments: const [
                      ButtonSegment(value: MouseButton.left, label: Text('Left'), tooltip: 'Tap = left click'),
                      ButtonSegment(value: MouseButton.right, label: Text('Right'), tooltip: 'Tap = right click'),
                      ButtonSegment(value: MouseButton.middle, label: Text('Mid'), tooltip: 'Tap = middle click'),
                    ],
                    selected: {_tapButton},
                    onSelectionChanged: (v) => setState(() => _tapButton = v.first),
                  ),
                  const SizedBox(width: 4),
                  FilterChip(
                    label: const Text('Hold'),
                    tooltip: 'Keep the left button pressed (drag with taps / trackpad)',
                    selected: c.heldButtons & MouseButton.left != 0,
                    onSelected: (on) => c.setButtons(on ? MouseButton.left : 0),
                  ),
                  wheel(Icons.keyboard_double_arrow_up, 'Scroll up', 3, 0),
                  wheel(Icons.keyboard_double_arrow_down, 'Scroll down', -3, 0),
                  IconButton(
                    tooltip: s.trackpadMode
                        ? 'Trackpad mode (tap to switch to tap-to-click)'
                        : 'Tap-to-click mode (tap to switch to trackpad)',
                    isSelected: s.trackpadMode,
                    onPressed: () => s.update((s) => s.trackpadMode = !s.trackpadMode),
                    icon: const Icon(Icons.touch_app_outlined),
                    selectedIcon: const Icon(Icons.mouse_outlined),
                  ),
                  IconButton(
                    tooltip: _zoomMode ? 'Zoom mode on: pinch/drag moves the picture' : 'Zoom the picture',
                    isSelected: _zoomMode,
                    onPressed: () => setState(() => _zoomMode = !_zoomMode),
                    icon: const Icon(Icons.zoom_in),
                    selectedIcon: const Icon(Icons.zoom_in_map),
                  ),
                  if (_transform.value != Matrix4.identity())
                    IconButton(
                      tooltip: 'Reset zoom',
                      onPressed: () => setState(() => _transform.value = Matrix4.identity()),
                      icon: const Icon(Icons.fit_screen),
                    ),
                  IconButton(
                    tooltip: 'Release all keys and buttons',
                    onPressed: () {
                      c.releaseAll();
                      ScaffoldMessenger.of(context)
                          .showSnackBar(const SnackBar(content: Text('Released every key and mouse button')));
                    },
                    icon: const Icon(Icons.back_hand_outlined),
                  ),
                ],
              ),
            ),
          ),
          // Always visible, also on a narrow phone screen
          Padding(
            padding: const EdgeInsets.only(right: 8, left: 4),
            child: FilledButton.tonalIcon(
              onPressed: () {
                setState(() => _keyboardOpen = !_keyboardOpen);
                if (_keyboardOpen) {
                  _typingFocus.requestFocus();
                } else {
                  _keyboardFocus.requestFocus();
                }
              },
              icon: Icon(_keyboardOpen ? Icons.keyboard_hide : Icons.keyboard),
              label: Text(_keyboardOpen ? 'Hide' : 'Keys'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionChip extends StatelessWidget {
  const _ConnectionChip({required this.client});
  final KvmClient client;

  @override
  Widget build(BuildContext context) {
    final c = client;
    final (color, text) = switch (c.connection) {
      KvmConnection.connected when c.videoOk => (
        Colors.green,
        '${c.pictureIsScreen ? 'NAS screen' : 'camera'} · ${c.pingMs ?? '–'} ms · ${c.videoFps.toStringAsFixed(0)} fps',
      ),
      KvmConnection.connected => (Colors.amber, c.videoPaused ? 'video paused' : 'no video'),
      KvmConnection.connecting => (Colors.amber, 'connecting'),
      KvmConnection.busy => (Colors.orange, 'in use'),
      KvmConnection.takenOver => (Colors.orange, 'taken over'),
      KvmConnection.disconnected => (Colors.grey, 'disconnected'),
      _ => (Colors.red, c.boardReachable ? 'input offline' : 'offline'),
    };
    return Tooltip(
      message: c.lastError ?? 'Board at ${c.host}',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, size: 10, color: color),
            const SizedBox(width: 4),
            Text(text, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}
