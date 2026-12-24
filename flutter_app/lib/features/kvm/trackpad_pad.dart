import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'kvm_client.dart';

/// A laptop-style trackpad under the picture: the relative mouse, independent of the camera and the calibration.
///   one finger = move the pointer, tap = left click, two-finger tap = right click,
///   long press and drag = drag (left button held), two fingers = scroll.
/// Below it, Left / Middle / Right buttons that stay pressed while the finger is on them (press one and move on the
/// pad with another finger to drag).
class TrackpadPanel extends StatelessWidget {
  const TrackpadPanel({super.key, required this.client, required this.speed});
  final KvmClient client;
  final double speed;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Column(
          children: [
            Expanded(
              child: TrackpadPad(client: client, speed: speed),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _PadButton(client: client, label: 'Left', button: MouseButton.left),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 2,
                    child: _PadButton(client: client, label: 'Middle', button: MouseButton.middle),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 3,
                    child: _PadButton(client: client, label: 'Right', button: MouseButton.right),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TrackpadPad extends StatefulWidget {
  const TrackpadPad({super.key, required this.client, required this.speed});
  final KvmClient client;
  final double speed;

  @override
  State<TrackpadPad> createState() => _TrackpadPadState();
}

class _TrackpadPadState extends State<TrackpadPad> {
  static const _scrollStepPx = 22.0; // same as on the picture
  KvmClient get c => widget.client;

  int _maxPointers = 0;
  double _travel = 0, _scrollAccX = 0, _scrollAccY = 0;
  DateTime _scaleStart = DateTime(2000);
  Offset _lastPos = Offset.zero;
  bool _dragging = false;

  void _moveBy(Offset d) => c.moveRelative(d.dx * widget.speed, d.dy * widget.speed);

  void _onScaleStart(ScaleStartDetails d) {
    c.useTrackpadMouse();
    _maxPointers = d.pointerCount;
    _travel = 0;
    _scrollAccX = _scrollAccY = 0;
    _scaleStart = DateTime.now();
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    _maxPointers = math.max(_maxPointers, d.pointerCount);
    _travel += d.focalPointDelta.distance;
    if (d.pointerCount >= 2) {
      // Fingers move down -> content moves down -> wheel up (like a phone / Mac trackpad)
      _scrollAccY += d.focalPointDelta.dy;
      _scrollAccX += d.focalPointDelta.dx;
      final v = (_scrollAccY / _scrollStepPx).truncate();
      final h = (-_scrollAccX / _scrollStepPx).truncate();
      if (v != 0 || h != 0) {
        c.wheel(v, h);
        _scrollAccY -= v * _scrollStepPx;
        _scrollAccX += h * _scrollStepPx;
      }
      return;
    }
    if (_maxPointers > 1) return; // lifting one finger of a scroll must not move the pointer
    _moveBy(d.focalPointDelta);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    final quick = DateTime.now().difference(_scaleStart).inMilliseconds < 300;
    if (_maxPointers == 2 && _travel < 12 && quick) c.click(MouseButton.right); // two-finger tap
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => c.useTrackpadMouse(),
      onTapUp: (_) => c.click(MouseButton.left),
      onLongPressStart: (d) {
        HapticFeedback.mediumImpact();
        c.useTrackpadMouse();
        _dragging = true;
        _lastPos = d.localPosition;
        c.setButtons(MouseButton.left);
      },
      onLongPressMoveUpdate: (d) {
        _moveBy(d.localPosition - _lastPos);
        _lastPos = d.localPosition;
      },
      onLongPressEnd: (_) {
        if (_dragging) c.setButtons(0);
        _dragging = false;
      },
      onScaleStart: _onScaleStart,
      onScaleUpdate: _onScaleUpdate,
      onScaleEnd: _onScaleEnd,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.mouse_outlined, color: scheme.onSurfaceVariant),
                const SizedBox(height: 4),
                Text(
                  'Trackpad: drag to move · tap = click\ntwo fingers = scroll · two-finger tap = right click',
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A mouse button that is held down while the finger is on it.
class _PadButton extends StatefulWidget {
  const _PadButton({required this.client, required this.label, required this.button});
  final KvmClient client;
  final String label;
  final int button;

  @override
  State<_PadButton> createState() => _PadButtonState();
}

class _PadButtonState extends State<_PadButton> {
  bool _down = false;

  void _press() {
    if (_down) return;
    HapticFeedback.selectionClick();
    final c = widget.client..useTrackpadMouse();
    c.setButtons(c.heldButtons | widget.button);
    setState(() => _down = true);
  }

  void _release() {
    if (!_down) return;
    final c = widget.client;
    c.setButtons(c.heldButtons & ~widget.button);
    setState(() => _down = false);
  }

  @override
  void dispose() {
    if (_down) widget.client.setButtons(widget.client.heldButtons & ~widget.button);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Listener(
      onPointerDown: (_) => _press(),
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 80),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _down ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Text(
          widget.label,
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: _down ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}
