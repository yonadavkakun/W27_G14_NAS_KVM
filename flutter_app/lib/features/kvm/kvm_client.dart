import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/app_settings.dart';
import '../../core/firebase_service.dart' show NasStatus;
import 'hid.dart';
import 'mjpeg.dart';

/// State of the input connection (= control of the computer).
enum KvmConnection { idle, connecting, connected, failed }

/// Where the picture comes from.
enum VideoSource {
  /// The board's camera, filming the monitor (works always: BIOS, boot, a frozen computer).
  camera,

  /// The NAS's own screen, sent by the NAS screen service while Linux runs (sharp, more FPS). The picture is
  /// exactly the screen, so a tap maps straight to screen coordinates, without the camera calibration.
  nasScreen,
}

/// State of a modifier key on the app's keyboard: off, for the next key only, or held down until unlocked.
enum ModState { off, once, locked }

/// Mouse buttons (same bits as the firmware).
abstract final class MouseButton {
  static const left = 1, right = 2, middle = 4, back = 8, forward = 16;
}

/// /status of the KVM board.
class KvmStatus {
  KvmStatus(this.json);
  final Map<String, dynamic> json;

  String get res => (json['res'] ?? 'hd') as String;
  int get quality => (json['q'] ?? 50) as int;
  bool get mirror => (json['mirror'] ?? 0) == 1;
  bool get flip => (json['flip'] ?? 0) == 1;
  bool get calibrated => json['calibrated'] == true;
  bool get calibrationStale => json['cal_stale'] == true;
  List<int> get corners => [for (final v in (json['cal'] as List? ?? const [])) (v as num).toInt()];
  double get boardFps => (json['fps'] as num?)?.toDouble() ?? 0;
  int get kbPerFrame => (json['kb_per_frame'] as num?)?.toInt() ?? 0;
  int get rssi => (json['rssi'] as num?)?.toInt() ?? 0;
  int get api => (json['api'] as num?)?.toInt() ?? 1;
  bool get tokenRequired => json['token'] == true;

  /// Open connections on the board: (port 80, port 81), or null with older firmware.
  (int, int)? get clients {
    final c = json['clients'];
    if (c is! List || c.length < 2) return null;
    return ((c[0] as num).toInt(), (c[1] as num).toInt());
  }

  /// Width / height of the camera image.
  double get aspect => resolutions[res]?.aspect ?? 16 / 9;

  static const resolutions = {
    'qvga': (label: '320×240', aspect: 4 / 3),
    'vga': (label: '640×480', aspect: 4 / 3),
    'svga': (label: '800×600', aspect: 4 / 3),
    'xga': (label: '1024×768', aspect: 4 / 3),
    'hd': (label: '1280×720', aspect: 16 / 9),
    'sxga': (label: '1280×1024', aspect: 5 / 4),
    'uxga': (label: '1600×1200', aspect: 4 / 3),
  };
}

/// /status of the NAS screen service (NAS/screen_stream).
class NasScreenStatus {
  NasScreenStatus(this.json);
  final Map<String, dynamic> json;

  /// The screen is being captured and frames are fresh.
  bool get ok => json['ok'] == true;
  int get width => (json['width'] as num?)?.toInt() ?? 0;
  int get height => (json['height'] as num?)?.toInt() ?? 0;
  double get fps => (json['fps'] as num?)?.toDouble() ?? 0;
  String get error => (json['error'] ?? '').toString();
  double get aspect => width > 0 && height > 0 ? width / height : 16 / 9;
}

/// Talks to the KVM board: video frames (HTTP, port 81), input (one WebSocket, in order), settings (HTTP).
/// While Linux runs on the NAS, the picture can come from the NAS screen service instead of the camera.
///
/// Input protocol (see ESP32/nas_controller/nas_controller.ino, "Input over WebSocket"): one command per line –
/// `m X Y` move (image coords), `M X Y` move (screen coords), `R DX DY` relative move (trackpad),
/// `T a|r` which mouse gets buttons/wheel (absolute / relative), `b MASK` hold buttons, `c MASK N` click,
/// `w V H` wheel, `d U` / `u U` key down / up (HID usage), `r` release all, `t TEXT` type, `p` ping.
/// With a token, the first line is `a TOKEN`. The board replies `pong` and `outside`.
/// Several apps may be connected at once ("one controller at a time" is planned).
class KvmClient extends ChangeNotifier {
  KvmClient(this.settings) {
    settings.addListener(_onSettingsChanged);
    _onSettingsChanged();
  }

  final AppSettings settings;

  /// Sends a command to the board through Firebase ("close_connections", "restart"). Set by app.dart for the
  /// homeowner only; null otherwise (then [closeAllConnections] asks the board directly).
  Future<void> Function(String action)? controllerCommand;

  KvmConnection connection = KvmConnection.idle;
  String? lastError;
  int? pingMs;
  KvmStatus? status;
  bool boardReachable = false;

  /// Latest frame (JPEG bytes) from [source].
  final frame = ValueNotifier<Uint8List?>(null);
  bool videoOk = false;

  /// Why the last video request failed (null while frames arrive).
  String? videoError;
  bool videoPaused = false;
  double videoFps = 0;
  VideoSource source = VideoSource.camera;
  NasScreenStatus? nasScreen;

  /// Short messages for the user ("outside the screen", errors).
  final _events = StreamController<String>.broadcast();
  Stream<String> get events => _events.stream;

  /// Tests replace the WebSocket with this.
  @visibleForTesting
  void Function(String message)? debugSink;

  // ---------- Lifecycle ----------
  int _users = 0;
  bool get active => _users > 0;
  WebSocketChannel? _ws;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _pingTimer, _statusTimer, _reconnectTimer;
  int _videoGen = 0;
  http.Client? _http; // status / settings
  http.Client? _videoHttp; // the running video request (closed to stop it at once)
  DateTime? _pingSentAt;

  /// Call from the KVM screen's initState / dispose. Leaving the KVM screen closes the connections.
  void start() {
    if (_users++ == 0) _open();
  }

  void stop() {
    if (_users > 0 && --_users == 0) _close();
  }

  /// After the address changed in the settings.
  void reconnect() {
    if (!active) return;
    _close();
    _open();
  }

  /// The board's address. With the default name (`nas-kvm.local`, or empty) the address the board reports in
  /// Firebase is used: a `.local` name only works on the home network and not through Tailscale, and the board's
  /// IP changes when it joins another network. An IP address typed in the settings always wins (e.g. a mock board).
  String get host {
    final typed = _hostOf(settings.kvmHost);
    final named = typed.isEmpty || typed.toLowerCase().endsWith('.local');
    return named && reportedBoardIp.isNotEmpty ? reportedBoardIp : typed;
  }

  /// brain_ip from Firebase /nas/status ('' = not known). Set by app.dart.
  String reportedBoardIp = '';

  void setReportedBoardIp(String ip) {
    final v = ip.trim() == '0.0.0.0' ? '' : ip.trim();
    if (v == reportedBoardIp) return;
    final before = host;
    reportedBoardIp = v;
    if (host == before) return;
    reconnect();
    notifyListeners();
  }

  /// The NAS address for its screen stream: the one the board reports (it finds the NAS on the network, and the
  /// hotspot's addresses change), else the NAS IP address setting.
  String get nasHost =>
      reportedNasIp.isNotEmpty && reportedNasIp != '0.0.0.0' ? reportedNasIp : _hostOf(settings.nasIp);

  /// nas_ip from the board's /nas/status ('' = not known yet).
  String reportedNasIp = '';
  DateTime _nasIpCheckedAt = DateTime(2000);

  static String _hostOf(String s) {
    var h = s.trim().replaceFirst(RegExp(r'^[a-z]+://'), '');
    final slash = h.indexOf('/');
    if (slash >= 0) h = h.substring(0, slash);
    return h;
  }

  Map<String, String>? get _tokenQuery => settings.kvmToken.isEmpty ? null : {'k': settings.kvmToken};

  /// The board's HTTP endpoints take the token as `auth` (`k` is the key name in /key?k=).
  Map<String, String>? get _authQuery => settings.kvmToken.isEmpty ? null : {'auth': settings.kvmToken};

  Uri _uri(String path, [Map<String, String>? query]) {
    final q = {...?query, ...?_authQuery};
    return Uri(scheme: 'http', host: host, port: settings.kvmPort, path: path, queryParameters: q.isEmpty ? null : q);
  }

  Uri _cameraUri(String path) =>
      Uri(scheme: 'http', host: host, port: settings.kvmVideoPort, path: path, queryParameters: _authQuery);
  Uri _nasScreenUri(String path) =>
      Uri(scheme: 'http', host: nasHost, port: settings.nasScreenPort, path: path, queryParameters: _tokenQuery);
  Uri get _wsUri => Uri(scheme: 'ws', host: host, port: settings.kvmPort, path: '/ws', queryParameters: _tokenQuery);

  void _open() {
    _failures = 0;
    _http = http.Client();
    _connectWs();
    _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) => _ping());
    _statusTimer = Timer.periodic(const Duration(seconds: 2), (_) => refreshStatus());
    refreshStatus();
  }

  void _close() {
    _dropControl();
    _pingTimer?.cancel();
    _statusTimer?.cancel();
    _http?.close();
    _http = null;
    connection = KvmConnection.idle;
  }

  /// Close the input connection and the video (releasing everything held on the computer first).
  void _dropControl() {
    if (connection == KvmConnection.connected) _sendNow('r'); // never leave keys held
    _reconnectTimer?.cancel();
    _moveTimer?.cancel();
    _pendingMove = null;
    _queue.clear();
    _stopVideo();
    _wsSub?.cancel();
    _ws?.sink.close();
    _ws = null;
    pingMs = null;
    _resetModifiers(send: false);
    heldButtons = 0;
  }

  Future<void> _connectWs() async {
    connection = KvmConnection.connecting;
    notifyListeners();
    final ch = WebSocketChannel.connect(_wsUri);
    _ws = ch;
    try {
      await ch.ready.timeout(const Duration(seconds: 5));
    } catch (e) {
      if (_ws != ch) return;
      _wsFailed('Could not open the input connection to $host ($e)');
      return;
    }
    if (_ws != ch) return;
    connection = KvmConnection.connected;
    lastError = null;
    _failures = 0;
    // The token as the first message: ESP-IDF 5.5 never shows the board the handshake URL (?k=).
    final hello = tokenLine;
    if (hello != null) _send(hello);
    _syncMouseTarget(force: true); // tell the board which mouse to use (trackpad = relative)
    notifyListeners();
    _wsSub = ch.stream.listen(
      (msg) {
        if (_ws == ch) _onMessage(msg.toString());
      },
      onDone: () {
        if (_ws == ch) _wsFailed('Input connection closed');
      },
      onError: (Object e) {
        if (_ws == ch) _wsFailed('Input connection error: $e');
      },
    );
    _ping();
    _startVideo();
  }

  int _failures = 0;

  /// Wait before the next attempt: 2, 4, 8, then 15 s. Each attempt opens new connections on the board, which
  /// has few sockets, so retrying every 2 s forever makes a full board worse.
  Duration get _retryDelay => Duration(seconds: _failures <= 1 ? 2 : (_failures == 2 ? 4 : (_failures == 3 ? 8 : 15)));

  /// `a TOKEN`, the first message on the input connection; null without a token.
  @visibleForTesting
  String? get tokenLine {
    final token = settings.kvmToken.trim();
    return token.isEmpty ? null : 'a $token';
  }

  void _wsFailed(String why) {
    connection = KvmConnection.failed; // first: don't send to a connection that is gone
    _dropControl();
    lastError = why;
    _failures++;
    notifyListeners();
    if (active) _reconnectTimer = Timer(_retryDelay, _connectWs);
  }

  @visibleForTesting
  void debugReceive(String msg) => _onMessage(msg);

  void _onMessage(String msg) {
    if (msg == 'pong') {
      final t = _pingSentAt;
      if (t != null) pingMs = DateTime.now().difference(t).inMilliseconds;
      notifyListeners();
    } else if (msg == 'outside') {
      _events.add('That point is outside the screen (re-calibrate if this is wrong)');
    } else if (msg.startsWith('err')) {
      _events.add('Board: $msg');
    }
  }

  void _ping() {
    if (connection != KvmConnection.connected) return;
    _pingSentAt = DateTime.now();
    _send('p');
  }

  // ---------- Status / settings over HTTP ----------
  Future<void> refreshStatus() async {
    final c = _http;
    if (c == null) return;
    await Future.wait([_refreshBoard(c), _refreshNasIp(c)]);
    if (c != _http) return;
    await _refreshNasScreen(c);
    if (c != _http) return;
    _checkVideoSource();
    notifyListeners();
  }

  Future<void> _refreshBoard(http.Client c) async {
    try {
      final r = await c.get(_uri('/status')).timeout(const Duration(seconds: 2));
      final s = KvmStatus(jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true)) as Map<String, dynamic>);
      final firstTime = status == null;
      status = s;
      boardReachable = true;
      if (firstTime && s.api < 4) {
        _events.add('The board runs old firmware: flash ESP32/nas_controller again (faster video)');
      }
    } catch (_) {
      boardReachable = false;
    }
  }

  /// Every 10 s: where the board sees the NAS.
  Future<void> _refreshNasIp(http.Client c) async {
    if (settings.videoSource == 'camera' || DateTime.now().difference(_nasIpCheckedAt).inSeconds < 10) return;
    _nasIpCheckedAt = DateTime.now();
    try {
      final r = await c.get(_uri('/nas/status')).timeout(const Duration(seconds: 2));
      final ip = ((jsonDecode(r.body) as Map)['nas_ip'] ?? '').toString().trim();
      if (ip.isNotEmpty) reportedNasIp = ip;
    } catch (_) {
      // board not reachable: keep the last known address
    }
  }

  Future<void> _refreshNasScreen(http.Client c) async {
    if (settings.videoSource == 'camera' || nasHost.isEmpty) {
      nasScreen = null;
      return;
    }
    try {
      final r = await c.get(_nasScreenUri('/status')).timeout(const Duration(seconds: 2));
      nasScreen = r.statusCode == 200 ? NasScreenStatus(jsonDecode(r.body) as Map<String, dynamic>) : null;
    } catch (_) {
      nasScreen = null; // NAS off, in the BIOS, still booting, or the service isn't installed
    }
  }

  Future<bool> _get(String path, Map<String, String> query) async {
    final c = _http ?? http.Client();
    try {
      final r = await c.get(_uri(path, query)).timeout(const Duration(seconds: 4));
      if (r.statusCode != 200) {
        _events.add('Board: ${r.body}');
        return false;
      }
      await refreshStatus();
      return true;
    } catch (e) {
      _events.add('Could not reach the board: $e');
      return false;
    }
  }

  // ---------- NAS power through the controller (local network / Tailscale) ----------
  /// The NAS state as the controller sees it (null = controller not reachable).
  Future<NasStatus?> controllerNasStatus() async {
    try {
      final r = await http.get(_uri('/nas/status')).timeout(const Duration(seconds: 3));
      return NasStatus.fromJson(jsonDecode(r.body));
    } catch (_) {
      return null;
    }
  }

  /// Ask the controller to send Wake-on-LAN: "sent", "already_on", "error" or "unreachable".
  Future<String> wakeViaController() async {
    try {
      final r = await http.post(_uri('/nas/wake')).timeout(const Duration(seconds: 5));
      return ((jsonDecode(r.body) as Map)['result'] ?? 'error').toString();
    } catch (_) {
      return 'unreachable';
    }
  }

  /// Close every connection on the board (apps, browser tabs, video viewers – ours too; we reconnect).
  /// Through Firebase when [controllerCommand] is set (works even when the board takes no new connections),
  /// otherwise straight to the board. Returns a message for the user.
  Future<String> closeAllConnections() async {
    final cmd = controllerCommand;
    if (cmd != null) {
      try {
        await cmd('close_connections');
        _scheduleReconnect();
        return 'Sent: the board will close all connections (the result appears in the Power tab, "Last command")';
      } catch (e) {
        return 'Could not send the command: $e';
      }
    }
    try {
      final r = await http.get(_uri('/connections/close')).timeout(const Duration(seconds: 4));
      _scheduleReconnect();
      return r.statusCode == 200 ? 'Board: ${r.body}' : 'Board answered ${r.statusCode}: ${r.body}';
    } catch (e) {
      return 'Could not reach the board: $e';
    }
  }

  /// Restart the board (homeowner, through Firebase). It is back in about 10–20 s.
  Future<String> restartBoard() async {
    final cmd = controllerCommand;
    if (cmd == null) return 'Only the homeowner can restart the board (through Firebase)';
    try {
      await cmd('restart');
      _scheduleReconnect(const Duration(seconds: 15));
      return 'Sent: the board restarts in a few seconds and is back in about 15 s';
    } catch (e) {
      return 'Could not send the command: $e';
    }
  }

  /// After closing connections / restarting: start over with fresh connections and short retries.
  void _scheduleReconnect([Duration after = const Duration(seconds: 3)]) {
    if (!active) return;
    Timer(after, () {
      if (!active) return;
      _close();
      _open();
      notifyListeners();
    });
  }

  Future<bool> setVideo({String? res, int? quality, bool? mirror, bool? flip}) {
    final s = status;
    return _get('/video', {
      'res': res ?? s?.res ?? 'hd',
      'q': '${quality ?? s?.quality ?? 50}',
      'mirror': (mirror ?? s?.mirror ?? false) ? '1' : '0',
      'flip': (flip ?? s?.flip ?? false) ? '1' : '0',
    });
  }

  /// Corners TL, TR, BR, BL in image coordinates 0..32767.
  Future<bool> calibrate(List<(int, int)> corners) => _get('/calibrate', {
    'c': [for (final (x, y) in corners) '$x,$y'].join(','),
  });

  Future<bool> clearCalibration() => _get('/calibrate', {'clear': '1'});

  // ---------- Video ----------
  void setVideoPaused(bool paused) {
    videoPaused = paused;
    if (paused) {
      _stopVideo();
    } else {
      _startVideo();
    }
    notifyListeners();
  }

  bool _forceCamera = false;

  /// Show the camera even when the NAS screen is available (the 4-corner calibration needs the camera picture).
  bool get forceCamera => _forceCamera;
  set forceCamera(bool v) {
    if (_forceCamera == v) return;
    _forceCamera = v;
    _checkVideoSource();
    notifyListeners();
  }

  /// Which source the picture should come from now.
  VideoSource get wantedSource {
    if (_forceCamera) return VideoSource.camera;
    return switch (settings.videoSource) {
      'camera' => VideoSource.camera,
      'nas' => VideoSource.nasScreen,
      _ => (nasScreen?.ok ?? false) ? VideoSource.nasScreen : VideoSource.camera,
    };
  }

  /// The picture is the computer's screen itself (not a camera photo of the monitor).
  bool get pictureIsScreen => source == VideoSource.nasScreen;

  /// Width / height of the picture.
  double get pictureAspect => pictureIsScreen ? (nasScreen?.aspect ?? 16 / 9) : (status?.aspect ?? 16 / 9);

  /// MJPEG stream, or one frame at a time. A browser can't read a stream through package:http (it buffers the
  /// whole response), so the web version always pulls frames.
  bool get streaming => settings.videoStream && !kIsWeb;

  void _checkVideoSource() {
    if (connection != KvmConnection.connected || videoPaused) return;
    if (wantedSource != source || (!_videoRunning)) _startVideo();
  }

  bool get _videoRunning => _videoHttp != null;

  void _startVideo() {
    _stopVideo();
    if (videoPaused || connection != KvmConnection.connected) return;
    final gen = _videoGen;
    source = wantedSource;
    final client = http.Client();
    _videoHttp = client;
    _frames = 0;
    _windowStart = DateTime.now();
    if (streaming) {
      _streamLoop(gen, client);
    } else {
      _pullLoop(gen, client);
    }
  }

  void _stopVideo() {
    _videoGen++;
    _videoHttp?.close();
    _videoHttp = null;
    videoOk = false;
    videoFps = 0;
  }

  int _frames = 0;
  DateTime _windowStart = DateTime.now();

  void _gotFrame(Uint8List bytes) {
    frame.value = bytes;
    videoError = null;
    _frames++;
    final elapsed = DateTime.now().difference(_windowStart).inMilliseconds;
    if (elapsed >= 2000) {
      videoFps = _frames * 1000 / elapsed;
      _frames = 0;
      _windowStart = DateTime.now();
      notifyListeners();
    }
    if (!videoOk) {
      videoOk = true;
      notifyListeners();
    }
  }

  void _videoLost([Object? error]) {
    final why = error == null ? null : _describe(error);
    if (videoOk || why != videoError) {
      videoOk = false;
      videoError = why;
      notifyListeners();
    }
  }

  static String _describe(Object e) {
    final s = e.toString();
    if (s.contains('HTTP 401')) return 'The board refused the video: wrong KVM token (HTTP 401)';
    if (e is TimeoutException) return 'The board did not answer in time (it may have no free connections)';
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  /// One frame per request: the next frame is requested only after this one arrived.
  Future<void> _pullLoop(int gen, http.Client c) async {
    final uri = source == VideoSource.nasScreen ? _nasScreenUri('/frame') : _cameraUri('/frame');
    while (gen == _videoGen) {
      try {
        final r = await c.get(uri).timeout(const Duration(seconds: 5));
        if (gen != _videoGen) return;
        if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
        _gotFrame(r.bodyBytes);
      } catch (e) {
        if (gen != _videoGen) return;
        _videoLost(e);
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  /// MJPEG: the sender pushes frames continuously, so capturing the next frame overlaps with sending this one.
  Future<void> _streamLoop(int gen, http.Client c) async {
    final nas = source == VideoSource.nasScreen;
    while (gen == _videoGen) {
      Object? error;
      try {
        // The board has one video slot: make a stale viewer (e.g. an app that was closed) let go of it
        // (through the status connection: the board keeps only a few sockets open on port 80)
        if (!nas) await (_http ?? c).get(_uri('/takeover')).timeout(const Duration(seconds: 3));
        if (gen != _videoGen) return;
        final resp = await c
            .send(http.Request('GET', nas ? _nasScreenUri('/stream') : _cameraUri('/stream')))
            .timeout(const Duration(seconds: 5));
        if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
        final parser = MjpegParser((f) {
          if (gen == _videoGen) _gotFrame(f);
        });
        await for (final chunk in resp.stream.timeout(const Duration(seconds: 5))) {
          if (gen != _videoGen) return;
          parser.add(chunk);
        }
      } catch (e) {
        error = e; // dropped, timed out, or the client was closed by _stopVideo
      }
      if (gen != _videoGen) return;
      _videoLost(error ?? 'The board ended the video stream');
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  // ---------- Sending input ----------
  final _queue = <String>[];
  bool _flushScheduled = false;
  String? _pendingMove;
  Timer? _moveTimer;
  DateTime _lastMoveSent = DateTime.fromMillisecondsSinceEpoch(0);
  static const _moveInterval = Duration(milliseconds: 25);

  void _send(String line) {
    _flushMove();
    _queue.add(line);
    if (!_flushScheduled) {
      _flushScheduled = true;
      scheduleMicrotask(_flush);
    }
  }

  void _flush() {
    _flushScheduled = false;
    if (_queue.isEmpty) return;
    final msg = _queue.join('\n');
    _queue.clear();
    _sendNow(msg);
  }

  void _sendNow(String msg) {
    final sink = debugSink;
    if (sink != null) {
      sink(msg);
    } else if (connection == KvmConnection.connected) {
      _ws?.sink.add(msg);
    }
  }

  /// Pointer moves are coalesced: at most one every 25 ms – the latest absolute position, or the sum of the
  /// relative moves (sub-pixel remainders are kept for the next one).
  void _queueMove(String? move, {bool immediate = false}) {
    if (move != null) _pendingMove = move;
    final since = DateTime.now().difference(_lastMoveSent);
    if (immediate || since >= _moveInterval) {
      _flushMove();
    } else {
      _moveTimer ??= Timer(_moveInterval - since, _flushMove);
    }
  }

  void _flushMove() {
    _moveTimer?.cancel();
    _moveTimer = null;
    final m = _pendingMove;
    final rx = _relX.truncate(), ry = _relY.truncate();
    if (m == null && rx == 0 && ry == 0) return;
    if (m != null) _queue.add(m);
    if (rx != 0 || ry != 0) {
      _queue.add('R $rx $ry');
      _relX -= rx;
      _relY -= ry;
    }
    _pendingMove = null;
    _lastMoveSent = DateTime.now();
    if (!_flushScheduled) {
      _flushScheduled = true;
      scheduleMicrotask(_flush);
    }
  }

  static int _clamp(int v) => v.clamp(0, 32767);

  /// Move to a point of the camera image (0..32767); the board maps it through the calibration.
  void moveImage(int x, int y, {bool immediate = false}) =>
      _queueMove('m ${_clamp(x)} ${_clamp(y)}', immediate: immediate);

  /// Move to a point of the computer's screen (0..32767), ignoring the calibration.
  void moveScreen(int x, int y, {bool immediate = false}) =>
      _queueMove('M ${_clamp(x)} ${_clamp(y)}', immediate: immediate);

  double _relX = 0, _relY = 0;

  /// Move the pointer like a normal mouse (trackpad mode), by [dx], [dy] mouse counts.
  void moveRelative(double dx, double dy) {
    _relX += dx;
    _relY += dy;
    _queueMove(null);
  }

  // Which of the board's two mice gets buttons and wheel: the absolute one (tap on the picture) or the
  // relative one (trackpad). Follows settings.trackpadMode.
  bool _relTarget = false;

  String _videoSettingsKey = '';

  void _onSettingsChanged() {
    _syncMouseTarget();
    final key = '${settings.videoSource}/${settings.videoStream}/${settings.nasIp}/${settings.nasScreenPort}';
    if (key == _videoSettingsKey) return;
    final first = _videoSettingsKey.isEmpty;
    _videoSettingsKey = key;
    if (!first && connection == KvmConnection.connected) {
      _startVideo();
      refreshStatus();
    }
  }

  bool? _trackpadSetting;

  /// Follows settings.trackpadMode when it changes (and on connect).
  void _syncMouseTarget({bool force = false}) {
    final want = settings.trackpadMode;
    if (!force && want == _trackpadSetting) return;
    _trackpadSetting = want;
    _setMouseTarget(want, force: force);
  }

  /// The trackpad under the picture is being used: its buttons and wheel must go to the relative mouse (the
  /// absolute mouse would first jump the pointer back to its own last position). Taps on the picture still work
  /// afterwards: they move the pointer with the absolute mouse, and the click lands where the pointer is.
  void useTrackpadMouse() => _setMouseTarget(true);

  void _setMouseTarget(bool relative, {bool force = false}) {
    if (!force && relative == _relTarget) return;
    _relTarget = relative;
    if (heldButtons != 0) heldButtons = 0; // the board releases the buttons when switching
    if (connection == KvmConnection.connected || debugSink != null) _send('T ${relative ? 'r' : 'a'}');
  }

  int heldButtons = 0;

  void setButtons(int mask) {
    heldButtons = mask;
    _send('b $mask');
    notifyListeners();
  }

  void click(int button, {int count = 1}) {
    final mods = _takeOneShotMods();
    for (final m in mods) {
      _send('d $m');
    }
    _send('c $button $count');
    for (final m in mods.reversed) {
      _send('u $m');
    }
    if (mods.isNotEmpty) notifyListeners();
  }

  /// Wheel notches: [vertical] > 0 scrolls up, [horizontal] > 0 scrolls right.
  void wheel(int vertical, [int horizontal = 0]) {
    if (vertical == 0 && horizontal == 0) return;
    _send('w $vertical $horizontal');
  }

  /// Raw key down/up (physical keyboard pass-through). No sticky modifiers.
  void rawKeyDown(int usage) => _send('d $usage');
  void rawKeyUp(int usage) => _send('u $usage');

  /// Release every key and button on the computer (panic button).
  void releaseAll() {
    _send('r');
    heldButtons = 0;
    _resetModifiers(send: false);
    notifyListeners();
  }

  // ---------- Keyboard with sticky modifiers ----------
  static const modifierKeys = [Hid.lCtrl, Hid.lShift, Hid.lAlt, Hid.lGui, Hid.rAlt];
  final Map<int, ModState> mods = {for (final m in modifierKeys) m: ModState.off};
  final Map<int, List<int>> _onceForKey = {};

  bool get anyModifierActive => mods.values.any((s) => s != ModState.off);

  /// Tap on a modifier: off -> next key only -> off. A locked modifier is released.
  void tapModifier(int usage) {
    final s = mods[usage]!;
    if (s == ModState.locked) {
      _send('u $usage');
      mods[usage] = ModState.off;
    } else {
      mods[usage] = s == ModState.off ? ModState.once : ModState.off;
    }
    notifyListeners();
  }

  /// Long press on a modifier: hold it down on the computer until tapped again (e.g. Shift+click).
  void lockModifier(int usage) {
    if (mods[usage] == ModState.locked) {
      tapModifier(usage);
      return;
    }
    mods[usage] = ModState.locked;
    _send('d $usage');
    notifyListeners();
  }

  void _resetModifiers({required bool send}) {
    for (final m in modifierKeys) {
      if (send && mods[m] == ModState.locked) _send('u $m');
      mods[m] = ModState.off;
    }
    _onceForKey.clear();
  }

  List<int> _takeOneShotMods() {
    final once = [
      for (final m in modifierKeys)
        if (mods[m] == ModState.once) m,
    ];
    for (final m in once) {
      mods[m] = ModState.off;
    }
    return once;
  }

  /// Key goes down (with any one-shot modifiers). Stays down until [releaseKey] – the computer
  /// auto-repeats it, like holding a real key.
  void pressKey(int usage) {
    if (Hid.isModifier(usage)) {
      _send('d $usage');
      return;
    }
    final once = _takeOneShotMods();
    _onceForKey[usage] = once;
    for (final m in once) {
      _send('d $m');
    }
    _send('d $usage');
    if (once.isNotEmpty) notifyListeners();
  }

  void releaseKey(int usage) {
    _send('u $usage');
    final once = _onceForKey.remove(usage) ?? const [];
    for (final m in once.reversed) {
      _send('u $m');
    }
  }

  void tapKey(int usage) {
    pressKey(usage);
    releaseKey(usage);
  }

  /// Press keys together (in order) and release them (in reverse), e.g. Ctrl+Alt+Del.
  void combo(List<int> usages) {
    final once = _takeOneShotMods();
    final all = [...once, ...usages.where((u) => !once.contains(u))];
    for (final u in all) {
      _send('d $u');
    }
    for (final u in all.reversed) {
      _send('u $u');
    }
    if (once.isNotEmpty) notifyListeners();
  }

  /// One character as a key press (US layout), with Shift if needed. False if it can't be typed.
  bool tapChar(String ch) {
    final k = Hid.fromChar(ch);
    if (k == null) return false;
    final (usage, shift) = k;
    if (shift) _send('d ${Hid.lShift}');
    tapKey(usage);
    if (shift) _send('u ${Hid.lShift}');
    return true;
  }

  /// Types text on the computer (US layout). Returns how many characters could not be typed
  /// (e.g. Hebrew letters). With a modifier active, each character is a key press (Ctrl+C...).
  int typeText(String text) {
    var skipped = 0;
    if (anyModifierActive) {
      for (final ch in text.split('')) {
        if (!tapChar(ch)) skipped++;
      }
      return skipped;
    }
    final run = StringBuffer();
    void flushRun() {
      if (run.isEmpty) return;
      _send('t $run');
      run.clear();
    }

    for (final ch in text.split('')) {
      final c = ch.codeUnitAt(0);
      if (c >= 0x20 && c < 0x7F) {
        run.write(ch);
        if (run.length >= 200) flushRun();
      } else if (ch == '\n' || ch == '\t') {
        flushRun();
        tapKey(ch == '\n' ? Hid.enter : Hid.tab);
      } else if (ch != '\r') {
        skipped++;
      }
    }
    flushRun();
    return skipped;
  }

  /// Linux Magic SysRq: Alt + SysRq + letter.
  void sysRq(String letter) => combo([Hid.lAlt, Hid.sysRq, Hid.letter(letter)]);

  /// The safe way to reboot a frozen Linux: R E I S U B with pauses.
  Future<void> sysRqReboot() async {
    for (final l in 'reisub'.split('')) {
      sysRq(l);
      await Future<void>.delayed(Duration(milliseconds: l == 'e' || l == 'i' ? 3000 : 1500));
    }
  }

  @override
  void dispose() {
    settings.removeListener(_onSettingsChanged);
    _close();
    _events.close();
    frame.dispose();
    super.dispose();
  }
}
