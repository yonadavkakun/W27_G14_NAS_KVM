// A fake KVM board, for working on the app without the ESP32-S3.
//
//   dart run tool/mock_board.dart            (control on :8080, video on :8081, fake NAS screen on :8090)
//
// In the app's Settings: address = this computer's IP (or localhost), control port 8080, video port 8081;
// NAS IP address = the same, to see the NAS screen (KVM settings -> Video = Auto / NAS screen).
// It serves /status, /video, /calibrate, /takeover, /frame and /stream (a drawn "screen" with the mouse pointer on
// it) and /ws (one controller at a time, like the firmware: busy / taken), and prints every input command it
// receives – so you can see exactly what the app would send to the board.
// The fake NAS screen (/status, /frame, /stream on :8090) is the same drawing in a different color.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const width = 640, height = 360;

var pointerX = 16383, pointerY = 16383, buttons = 0;
var relative = false; // T r = trackpad (relative mouse)
var nasState = 'off'; // the fake NAS: "boots" 8 s after a Wake-on-LAN packet
DateTime? wakeAt;
var res = 'hd', quality = 50, mirror = 0, flip = 0;
List<int>? corners;
var typed = StringBuffer();
final keysDown = <int>{};
var frames = 0;
var fps = 0.0;
var windowStart = DateTime.now();
WebSocket? client;
var clientName = '';
var lastInput = DateTime.now();
var streamGeneration = 0;
const lockIdleS = 300; // like CONTROL_LOCK_IDLE_S in the firmware

Future<void> main(List<String> args) async {
  final controlPort = args.isNotEmpty ? int.parse(args[0]) : 8080;
  final videoPort = args.length > 1 ? int.parse(args[1]) : 8081;
  final screenPort = args.length > 2 ? int.parse(args[2]) : 8090;
  final control = await HttpServer.bind(InternetAddress.anyIPv4, controlPort);
  final video = await HttpServer.bind(InternetAddress.anyIPv4, videoPort);
  final screen = await HttpServer.bind(InternetAddress.anyIPv4, screenPort);
  stdout.writeln(
    'Mock KVM board: control http://localhost:$controlPort  video http://localhost:$videoPort/stream  '
    'NAS screen http://localhost:$screenPort/stream',
  );
  control.listen(_control);
  video.listen(_video);
  screen.listen(_nasScreen);
}

void _cors(HttpResponse r) => r.headers.set('Access-Control-Allow-Origin', '*');

Future<void> _control(HttpRequest req) async {
  final q = req.uri.queryParameters;
  final r = req.response;
  _cors(r);
  switch (req.uri.path) {
    case '/ws':
      final name = q['name'] ?? 'someone';
      final ws = await WebSocketTransformer.upgrade(req);
      final old = client;
      final idle = DateTime.now().difference(lastInput).inSeconds;
      if (old != null && q['force'] != '1' && idle < lockIdleS) {
        ws.add('busy $idle $clientName');
        await ws.close();
        stdout.writeln('ws: $name tried to connect, but $clientName is in control (idle $idle s)');
        return;
      }
      if (old != null) {
        old.add('taken $name');
        stdout.writeln('ws: $name took over from $clientName');
        await old.close();
      }
      client = ws;
      clientName = name;
      lastInput = DateTime.now();
      stdout.writeln('ws: $name connected');
      ws.listen(
        (msg) {
          if (client != ws) return; // input only from the app in control
          for (final line in (msg as String).split('\n')) {
            if (line.isNotEmpty && line[0] != 'p') lastInput = DateTime.now();
            _command(ws, line);
          }
        },
        onDone: () {
          if (client == ws) {
            client = null;
            keysDown.clear();
            buttons = 0;
            stdout.writeln('ws: app disconnected – released all');
          }
        },
      );
      return;
    case '/status':
      r.headers.contentType = ContentType.json;
      r.write(
        jsonEncode({
          'uptime_s': 1,
          'rssi': -55,
          'streaming': true,
          'fps': fps,
          'kb_per_frame': 30,
          'res': res,
          'q': quality,
          'mirror': mirror,
          'flip': flip,
          'calibrated': corners != null,
          'cal_stale': false,
          'cal': corners ?? List.filled(8, 0),
          'free_psram': 4000000,
          'api': 4,
          'ws_client': client != null,
          'controller': client == null ? '' : clientName,
          'controller_idle_s': client == null ? 0 : DateTime.now().difference(lastInput).inSeconds,
          'token': false,
        }),
      );
    case '/nas/status':
      final since = wakeAt == null ? 0 : DateTime.now().difference(wakeAt!).inSeconds;
      if (nasState == 'waking' && since >= 8) nasState = 'on';
      r.headers.contentType = ContentType.json;
      r.write(
        jsonEncode({
          'state': nasState,
          'nas_ip': '10.0.0.5',
          'since_wake_s': since,
          'last_boot_s': nasState == 'on' && wakeAt != null ? 8 : 0,
          'firebase': 'off',
        }),
      );
    case '/nas/wake':
      r.headers.contentType = ContentType.json;
      if (req.method != 'POST') {
        r.statusCode = 405;
      } else if (nasState == 'on') {
        r.write('{"result":"already_on"}');
      } else {
        nasState = 'waking';
        wakeAt = DateTime.now();
        stdout.writeln('nas: Wake-on-LAN packet sent');
        r.write('{"result":"sent"}');
      }
    case '/takeover':
      streamGeneration++;
      r.write('ok');
    case '/video':
      res = q['res'] ?? res;
      quality = int.tryParse(q['q'] ?? '') ?? quality;
      mirror = int.tryParse(q['mirror'] ?? '') ?? mirror;
      flip = int.tryParse(q['flip'] ?? '') ?? flip;
      stdout.writeln('video: $res q$quality mirror $mirror flip $flip');
      r.write('ok');
    case '/calibrate':
      if (q['clear'] == '1') {
        corners = null;
      } else {
        corners = q['c']!.split(',').map(int.parse).toList();
      }
      stdout.writeln('calibrate: ${corners ?? 'cleared'}');
      r.write('ok');
    default:
      r.statusCode = 404;
  }
  await r.close();
}

void _command(WebSocket ws, String line) {
  if (line.isEmpty) return;
  final parts = line.split(' ');
  int n(int i) => int.tryParse(parts[i]) ?? 0;
  switch (parts[0]) {
    case 'm' || 'M':
      pointerX = n(1);
      pointerY = n(2);
      return; // too many to print
    case 'R':
      // relative mouse: ~17 screen units per mouse count (as if the screen were 1920 pixels wide)
      pointerX = (pointerX + n(1) * 17).clamp(0, 32767);
      pointerY = (pointerY + n(2) * 30).clamp(0, 32767);
      return;
    case 'T':
      relative = parts.length > 1 && parts[1] == 'r';
      buttons = 0;
    case 'p':
      ws.add('pong');
      return;
    case 'b':
      buttons = n(1);
    case 'd':
      keysDown.add(n(1));
    case 'u':
      keysDown.remove(n(1));
    case 'r':
      keysDown.clear();
      buttons = 0;
    case 't':
      typed.write(line.substring(2));
  }
  stdout.writeln(
    'ws: $line   (pointer $pointerX,$pointerY  buttons $buttons  keys down $keysDown  '
    '${relative ? 'relative' : 'absolute'} mouse)',
  );
}

Future<void> _video(HttpRequest req) async {
  final r = req.response;
  _cors(r);
  switch (req.uri.path) {
    case '/frame':
      await Future<void>.delayed(const Duration(milliseconds: 60)); // ~ camera frame time
      r.headers.contentType = ContentType('image', 'png');
      r.add(_drawFrame());
      await r.close();
      _countFrame();
    case '/stream':
      final gen = streamGeneration;
      await _stream(r, () => _drawFrame(), until: () => gen != streamGeneration, delayMs: 60);
    default:
      r.statusCode = 404;
      await r.close();
  }
}

/// The fake NAS screen service (NAS/screen_stream): the same drawing, in another color, without calibration.
Future<void> _nasScreen(HttpRequest req) async {
  final r = req.response;
  _cors(r);
  switch (req.uri.path) {
    case '/status':
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode({'ok': true, 'width': width, 'height': height, 'fps': 20, 'viewers': 0, 'error': ''}));
      await r.close();
    case '/frame':
      await Future<void>.delayed(const Duration(milliseconds: 50)); // like the real service: the next new frame
      r.headers.contentType = ContentType('image', 'png');
      r.add(_drawFrame(nasScreen: true));
      await r.close();
    case '/stream':
      await _stream(r, () => _drawFrame(nasScreen: true), until: () => false, delayMs: 50);
    default:
      r.statusCode = 404;
      await r.close();
  }
}

/// MJPEG-style multipart stream (PNG parts here), like the board's /stream and the NAS screen service.
Future<void> _stream(
  HttpResponse r,
  Uint8List Function() draw, {
  required bool Function() until,
  required int delayMs,
}) async {
  r.headers.set(HttpHeaders.contentTypeHeader, 'multipart/x-mixed-replace; boundary=frame');
  r.bufferOutput = false;
  try {
    while (!until()) {
      final img = draw();
      r.add(ascii.encode('\r\n--frame\r\nContent-Type: image/png\r\nContent-Length: ${img.length}\r\n\r\n'));
      r.add(img);
      await r.flush();
      _countFrame();
      await Future<void>.delayed(Duration(milliseconds: delayMs));
    }
    await r.close();
  } catch (_) {
    // viewer went away
  }
}

void _countFrame() {
  frames++;
  final ms = DateTime.now().difference(windowStart).inMilliseconds;
  if (ms > 2000) {
    fps = frames * 1000 / ms;
    frames = 0;
    windowStart = DateTime.now();
  }
}

/// A fake desktop: a title bar, a window, and the pointer (red while a button is held).
Uint8List _drawFrame({bool nasScreen = false}) {
  final px = Uint8List(width * height * 3);
  void set(int x, int y, int r, int g, int b) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    final i = (y * width + x) * 3;
    px[i] = r;
    px[i + 1] = g;
    px[i + 2] = b;
  }

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (nasScreen) {
        set(x, y, 60 + x ~/ 12, 30, 70 + y ~/ 5); // purple-ish: the "NAS screen"
      } else {
        set(x, y, 20, 40 + y ~/ 6, 90 + x ~/ 10);
      }
    }
  }
  for (var y = 0; y < 22; y++) {
    for (var x = 0; x < width; x++) {
      set(x, y, 30, 30, 30);
    }
  }
  for (var y = 80; y < 260; y++) {
    for (var x = 160; x < 480; x++) {
      final title = y < 104;
      set(x, y, title ? 70 : 235, title ? 110 : 235, title ? 200 : 235);
    }
  }
  // "Typed" characters as little blocks inside the window
  final t = typed.toString();
  for (var i = 0; i < t.length && i < 70; i++) {
    final cx = 172 + (i % 35) * 9, cy = 116 + (i ~/ 35) * 14;
    if (t[i] == ' ') continue;
    for (var y = 0; y < 10; y++) {
      for (var x = 0; x < 6; x++) {
        set(cx + x, cy + y, 40, 40, 40);
      }
    }
  }
  // Pointer
  final x0 = pointerX * width ~/ 32768, y0 = pointerY * height ~/ 32768;
  final (r, g, b) = buttons != 0 ? (255, 40, 40) : (255, 255, 255);
  for (var d = -9; d <= 9; d++) {
    for (var w = -1; w <= 1; w++) {
      set(x0 + d, y0 + w, r, g, b);
      set(x0 + w, y0 + d, r, g, b);
    }
  }
  return _png(px);
}

Uint8List _png(Uint8List rgb) {
  final raw = BytesBuilder();
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    raw.add(Uint8List.sublistView(rgb, y * width * 3, (y + 1) * width * 3));
  }
  final out = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final td = [...ascii.encode(type), ...data];
    out
      ..add(_u32(data.length))
      ..add(td)
      ..add(_u32(_crc(td)));
  }

  chunk('IHDR', [..._u32(width), ..._u32(height), 8, 2, 0, 0, 0]);
  chunk('IDAT', ZLibEncoder(level: 1).convert(raw.takeBytes()));
  chunk('IEND', []);
  return out.takeBytes();
}

List<int> _u32(int v) => [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255];

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}
