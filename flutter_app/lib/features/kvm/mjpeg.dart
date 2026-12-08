import 'dart:convert';
import 'dart:typed_data';

/// Splits an MJPEG (`multipart/x-mixed-replace`) HTTP body into frames.
///
/// Every part has a header with `Content-Length`, as the KVM board (`/stream` on port 81) and the NAS screen
/// service (`NAS/screen_stream`) send it:
///
///     --boundary\r\nContent-Type: image/jpeg\r\nContent-Length: 12345\r\n\r\n<12345 bytes>\r\n--boundary ...
///
/// Feed the body chunks in order with [add]; [onFrame] gets each complete frame.
class MjpegParser {
  MjpegParser(this.onFrame);

  final void Function(Uint8List frame) onFrame;

  /// Nothing sensible should need more than this; a broken stream is dropped instead of eating memory.
  static const maxBuffer = 8 * 1024 * 1024;

  Uint8List _buf = Uint8List(256 * 1024);
  int _len = 0;
  int? _bodyLength; // set once the current part's header has been read

  static final _contentLength = RegExp(r'content-length:\s*(\d+)', caseSensitive: false);

  void add(List<int> chunk) {
    if (_len + chunk.length > _buf.length) {
      if (_len + chunk.length > maxBuffer) {
        reset();
        return;
      }
      var size = _buf.length;
      while (size < _len + chunk.length) {
        size *= 2;
      }
      _buf = Uint8List(size)..setRange(0, _len, _buf);
    }
    _buf.setRange(_len, _len + chunk.length, chunk);
    _len += chunk.length;
    _parse();
  }

  void reset() {
    _len = 0;
    _bodyLength = null;
  }

  void _parse() {
    var pos = 0;
    while (true) {
      if (_bodyLength == null) {
        final end = _headerEnd(pos);
        if (end < 0) break;
        final header = latin1.decode(Uint8List.sublistView(_buf, pos, end));
        pos = end + 4;
        final m = _contentLength.firstMatch(header);
        if (m == null) continue; // not a part header: skip it
        _bodyLength = int.parse(m[1]!);
        if (_bodyLength! > maxBuffer) {
          reset();
          return;
        }
      }
      final n = _bodyLength!;
      if (_len - pos < n) break;
      onFrame(Uint8List.fromList(Uint8List.sublistView(_buf, pos, pos + n)));
      pos += n;
      _bodyLength = null;
    }
    if (pos > 0) {
      _buf.setRange(0, _len - pos, _buf, pos);
      _len -= pos;
    }
  }

  /// Index of the next "\r\n\r\n" at or after [from], or -1.
  int _headerEnd(int from) {
    for (var i = from; i + 3 < _len; i++) {
      if (_buf[i] == 13 && _buf[i + 1] == 10 && _buf[i + 2] == 13 && _buf[i + 3] == 10) return i;
    }
    return -1;
  }
}
