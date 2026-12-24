import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'kvm_client.dart';

/// The camera picture of the computer's screen, and every mouse gesture on it.
///
/// Direct mode (default) – the pointer goes where you touch:
///   tap = click (the button chosen in the toolbar), two quick taps = double click,
///   long press = right click, long press and drag = drag (left button held),
///   one finger swipe = move the pointer without clicking (hover), two fingers = scroll.
/// Trackpad mode – a real (relative) mouse, like a laptop trackpad; the whole area is the pad, the picture
///   is only for looking: one finger = move the pointer, tap = click, two-finger tap = right click,
///   long press and drag = drag, two fingers = scroll. Doesn't depend on the camera or the calibration.
/// View mode (zoom button) – pinch and drag zoom the picture instead; taps still click.
class VideoSurface extends StatefulWidget {
  const VideoSurface({
    super.key,
    required this.client,
    required this.trackpad,
    required this.trackpadSpeed,
    required this.zoomMode,
    required this.tapButton,
    required this.calibrating,
    required this.onCalibrationPoint,
    required this.calibrationPoints,
    required this.transform,
  });

  final KvmClient client;
  final bool trackpad;
  final double trackpadSpeed;
  final bool zoomMode;
  final int tapButton;
  final bool calibrating;
  final void Function(int x, int y) onCalibrationPoint;
  final List<(int, int)> calibrationPoints;
  final TransformationController transform;

  @override
  State<VideoSurface> createState() => _VideoSurfaceState();
}

class _VideoSurfaceState extends State<VideoSurface> {
  static const _scrollStepPx = 22.0;

  KvmClient get c => widget.client;
  Size _size = Size.zero;

  // gesture state
  bool _dragging = false;
  Offset _lastPos = Offset.zero;
  double _scrollAccY = 0, _scrollAccX = 0;
  int _maxPointers = 0;
  double _travel = 0;
  DateTime _scaleStart = DateTime.now();

  (int, int) _toImage(Offset p) {
    final w = _size.width <= 0 ? 1.0 : _size.width;
    final h = _size.height <= 0 ? 1.0 : _size.height;
    final fx = (p.dx / w).clamp(0.0, 1.0);
    final fy = (p.dy / h).clamp(0.0, 1.0);
    return ((fx * 32767).round(), (fy * 32767).round());
  }

  /// Camera picture: image coordinates, mapped by the board through the calibration.
  /// NAS screen picture: the picture IS the screen, so screen coordinates directly.
  void _moveTo(Offset p, {bool immediate = false}) {
    final (x, y) = _toImage(p);
    if (c.pictureIsScreen) {
      c.moveScreen(x, y, immediate: immediate);
    } else {
      c.moveImage(x, y, immediate: immediate);
    }
  }

  /// Finger movement in logical pixels -> mouse counts (the computer adds its own pointer acceleration).
  void _trackpadBy(Offset delta) => c.moveRelative(delta.dx * widget.trackpadSpeed, delta.dy * widget.trackpadSpeed);

  // ---------- tap ----------
  void _onTapUp(TapUpDetails d) {
    if (widget.calibrating) {
      final (x, y) = _toImage(d.localPosition);
      widget.onCalibrationPoint(x, y);
      return;
    }
    if (!widget.trackpad) _moveTo(d.localPosition, immediate: true);
    c.click(widget.tapButton);
  }

  // ---------- long press: right click, or drag ----------
  void _onLongPressStart(LongPressStartDetails d) {
    if (widget.calibrating) return;
    HapticFeedback.mediumImpact();
    _dragging = false;
    _lastPos = d.localPosition;
    if (widget.trackpad) {
      _dragging = true; // trackpad: long press always starts a drag
      c.setButtons(MouseButton.left);
    } else {
      _moveTo(d.localPosition, immediate: true);
    }
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    if (widget.calibrating) return;
    if (widget.trackpad) {
      _trackpadBy(d.localPosition - _lastPos);
      _lastPos = d.localPosition;
      return;
    }
    if (!_dragging && d.localOffsetFromOrigin.distance > 8) {
      _dragging = true;
      HapticFeedback.selectionClick();
      c.setButtons(MouseButton.left);
    }
    if (_dragging) _moveTo(d.localPosition);
  }

  void _onLongPressEnd(LongPressEndDetails d) {
    if (widget.calibrating) return;
    if (_dragging) {
      if (!widget.trackpad) _moveTo(d.localPosition, immediate: true);
      c.setButtons(0);
    } else {
      c.click(MouseButton.right);
    }
    _dragging = false;
  }

  // ---------- swipe: hover / trackpad move, two fingers: scroll ----------
  void _onScaleStart(ScaleStartDetails d) {
    _maxPointers = d.pointerCount;
    _travel = 0;
    _scrollAccX = _scrollAccY = 0;
    _scaleStart = DateTime.now();
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (widget.calibrating) return;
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
    if (widget.trackpad) {
      _trackpadBy(d.focalPointDelta);
    } else {
      _moveTo(d.localFocalPoint);
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (widget.calibrating) return;
    final quick = DateTime.now().difference(_scaleStart).inMilliseconds < 300;
    if (_maxPointers == 2 && _travel < 12 && quick) {
      c.click(MouseButton.right); // two-finger tap
    }
  }

  @override
  Widget build(BuildContext context) {
    // Trackpad mode: the whole area (also around the picture) is the pad
    final pad = widget.trackpad && !widget.zoomMode && !widget.calibrating;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final status = c.status;
        final aspect = c.pictureAspect;
        final picture = Center(
          child: AspectRatio(
            aspectRatio: aspect,
            child: ClipRect(
              child: InteractiveViewer(
                transformationController: widget.transform,
                panEnabled: widget.zoomMode,
                scaleEnabled: widget.zoomMode,
                minScale: 1,
                maxScale: 6,
                child: LayoutBuilder(
                  builder: (context, box) {
                    _size = box.biggest;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        const ColoredBox(color: Colors.black),
                        if (c.videoOk) LiveFrame(frame: c.frame) else _NoVideo(client: c),
                        CustomPaint(
                          painter: _OverlayPainter(
                            corners: (status?.calibrated ?? false) && !widget.calibrating && !c.pictureIsScreen
                                ? status!.corners
                                : const [],
                            points: widget.calibrationPoints,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                        if (widget.zoomMode)
                          GestureDetector(behavior: HitTestBehavior.translucent, onTapUp: _onTapUp)
                        else if (!pad)
                          _gestures(),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        if (!pad) return picture;
        return Stack(
          fit: StackFit.expand,
          children: [
            picture,
            _gestures(),
            Positioned(
              left: 8,
              top: 8,
              child: IgnorePointer(
                child: Chip(
                  avatar: const Icon(Icons.mouse_outlined, size: 16),
                  label: const Text('Trackpad – drag anywhere'),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _gestures() => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapUp: _onTapUp,
    onLongPressStart: _onLongPressStart,
    onLongPressMoveUpdate: _onLongPressMove,
    onLongPressEnd: _onLongPressEnd,
    onScaleStart: _onScaleStart,
    onScaleUpdate: _onScaleUpdate,
    onScaleEnd: _onScaleEnd,
  );
}

/// Shows the newest frame. At most one frame is decoded at a time, and frames that arrive meanwhile are skipped
/// (only the newest waits), so a phone that decodes slower than the frames arrive shows the picture late by at
/// most one frame instead of falling further and further behind the clicks.
class LiveFrame extends StatefulWidget {
  const LiveFrame({super.key, required this.frame});
  final ValueListenable<Uint8List?> frame;

  @override
  State<LiveFrame> createState() => _LiveFrameState();
}

class _LiveFrameState extends State<LiveFrame> {
  ui.Image? _image;
  Uint8List? _pending;
  bool _decoding = false;

  @override
  void initState() {
    super.initState();
    widget.frame.addListener(_onFrame);
    _onFrame();
  }

  @override
  void didUpdateWidget(LiveFrame old) {
    super.didUpdateWidget(old);
    if (old.frame != widget.frame) {
      old.frame.removeListener(_onFrame);
      widget.frame.addListener(_onFrame);
    }
  }

  @override
  void dispose() {
    widget.frame.removeListener(_onFrame);
    _image?.dispose();
    super.dispose();
  }

  void _onFrame() {
    final bytes = widget.frame.value;
    if (bytes == null) return;
    _pending = bytes; // replaces a frame that is still waiting
    if (!_decoding) _decodeNext();
  }

  Future<void> _decodeNext() async {
    final bytes = _pending;
    _pending = null;
    if (bytes == null) return;
    _decoding = true;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
      } else {
        setState(() {
          _image?.dispose(); // RawImage keeps its own clone
          _image = frame.image;
        });
      }
    } catch (_) {
      // a broken frame: skip it
    }
    _decoding = false;
    if (mounted && _pending != null) _decodeNext();
  }

  @override
  Widget build(BuildContext context) => RawImage(image: _image, fit: BoxFit.fill);
}

class _NoVideo extends StatelessWidget {
  const _NoVideo({required this.client});
  final KvmClient client;

  @override
  Widget build(BuildContext context) {
    // Say why there is no picture: the video starts only after the input connection is open.
    final reason = client.connection == KvmConnection.failed
        ? 'Input connection: ${client.lastError ?? 'failed'}'
        : client.videoError;
    final open = client.status?.clients;
    final text = client.videoPaused
        ? 'Video paused'
        : client.boardReachable
        ? [
            'Waiting for video...',
            ?reason,
            if (open != null) 'Open connections on the board: ${open.$1}/4 (port 80), ${open.$2}/3 (port 81)',
            if (reason != null) 'Stuck? ⚙ → Connections → Close all connections',
          ].join('\n')
        : 'Board not reachable at ${client.host}\nCheck the address in Settings'
              '${client.controllerCommand != null ? '\nStuck? ⚙ → Connections → Close all / Restart the board' : ''}';
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!client.videoPaused) const CircularProgressIndicator(strokeWidth: 2),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70),
          ),
        ],
      ),
    );
  }
}

/// Draws the calibrated screen outline and the corners tapped so far, in 0..32767 image coordinates.
class _OverlayPainter extends CustomPainter {
  _OverlayPainter({required this.corners, required this.points, required this.color});
  final List<int> corners;
  final List<(int, int)> points;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    Offset p(num x, num y) => Offset(x / 32767 * size.width, y / 32767 * size.height);
    if (corners.length == 8) {
      final path = Path()..moveTo(p(corners[0], corners[1]).dx, p(corners[0], corners[1]).dy);
      for (var i = 2; i < 8; i += 2) {
        final q = p(corners[i], corners[i + 1]);
        path.lineTo(q.dx, q.dy);
      }
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: 0.8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
    for (final (i, (x, y)) in points.indexed) {
      final q = p(x, y);
      canvas.drawCircle(q, 9, Paint()..color = Colors.amber);
      final tp = TextPainter(
        text: TextSpan(
          text: '${i + 1}',
          style: const TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.bold),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, q - Offset(tp.width / 2, tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) => old.corners != corners || old.points != points || old.color != color;
}
