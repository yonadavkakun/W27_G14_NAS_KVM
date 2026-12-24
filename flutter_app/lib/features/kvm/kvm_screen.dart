import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import 'hid.dart';
import 'keyboard_panel.dart';
import 'kvm_client.dart';
import 'kvm_settings_sheet.dart';
import 'trackpad_pad.dart';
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
  }

  @override
  void dispose() {
    _releasePhysical();
    _eventsSub?.cancel();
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
          'LAYOUT: the picture at the top (on the left when the phone is sideways), the controls below it '
          '(on the right). "Keys" switches the controls to the keyboard, "Mouse" back to the trackpad.\n\n'
          'TRACKPAD (below the picture) – a real mouse, like a laptop\n'
          '• Slide one finger – move the pointer · Tap – click · Two-finger tap – right click\n'
          '• Long press, then drag – drag · Two fingers – scroll\n'
          '• Left / Middle / Right stay pressed while your finger is on them (hold one and move on the pad to drag)\n\n'
          'ON THE PICTURE, TAP TO CLICK mode\n'
          '• Tap – click where you tap (button chosen below the video)\n'
          '• Two quick taps – double click\n'
          '• Long press – right click\n'
          '• Long press, then drag – drag (select text, move windows)\n'
          '• Swipe with one finger – move the pointer without clicking\n'
          '• Two fingers – scroll (up/down and sideways)\n\n'
          'ON THE PICTURE, TRACKPAD mode (mouse icon in the bar) – the picture works like the trackpad\n'
          '• Slide one finger anywhere on the picture – move the pointer\n'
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
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    // By the phone's orientation, not by the space left: the phone's keyboard makes the area
                    // short and wide, and the layout must not flip then.
                    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
                      // Landscape: the picture on the left, the controls on the right
                      final panel = (box.maxWidth * 0.42).clamp(300.0, 440.0);
                      return Row(
                        children: [
                          Expanded(child: _video(full)),
                          const VerticalDivider(width: 1),
                          SizedBox(
                            width: panel,
                            child: _controls(header: !full),
                          ),
                        ],
                      );
                    }
                    // Portrait: the picture at the top, as tall as it needs for the full width; the controls
                    // below. When the phone's keyboard opens, the picture gets smaller but stays visible.
                    const minControls = 230.0;
                    final want = box.maxWidth / c.pictureAspect;
                    final videoH = math.max(110.0, math.min(want, box.maxHeight - minControls));
                    return Column(
                      children: [
                        SizedBox(height: videoH, child: _video(full)),
                        const Divider(height: 1),
                        Expanded(child: _controls()),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
        if (full) return Scaffold(backgroundColor: Colors.black, body: body);
        // Sideways there is no top bar: its buttons are at the top of the controls, the picture gets the height
        if (MediaQuery.orientationOf(context) == Orientation.landscape) return Scaffold(body: SafeArea(child: body));
        return Scaffold(
          appBar: AppBar(title: const Text('KVM'), actions: _topActions()),
          body: body,
        );
      },
    );
  }

  /// The picture (camera or NAS screen) with every gesture on it.
  Widget _video(bool full) => Listener(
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
  );

  List<Widget> _topActions() => [
    _ConnectionChip(client: c),
    IconButton(tooltip: 'Help', onPressed: _showHelp, icon: const Icon(Icons.help_outline)),
    IconButton(tooltip: 'Video, calibration, mouse', onPressed: _openSettings, icon: const Icon(Icons.tune)),
    IconButton(tooltip: 'Full screen', onPressed: () => _setFullscreen(true), icon: const Icon(Icons.fullscreen)),
  ];

  /// Everything that controls the computer: the mouse bar, and below it the trackpad or the keyboard.
  /// [header]: the top bar's status and buttons too (sideways, where there is no top bar).
  Widget _controls({bool header = false}) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Column(
      children: [
        if (header)
          SizedBox(
            height: 44,
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: _topActions()),
          ),
        _mouseBar(),
        Expanded(
          child: _keyboardOpen
              ? KeyboardPanel(client: c, typingFocus: _typingFocus)
              : TrackpadPanel(client: c, speed: s.trackpadSpeed),
        ),
      ],
    ),
  );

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
              icon: Icon(_keyboardOpen ? Icons.mouse_outlined : Icons.keyboard),
              label: Text(_keyboardOpen ? 'Mouse' : 'Keys'),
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
