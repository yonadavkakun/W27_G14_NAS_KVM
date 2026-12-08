import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/features/kvm/mjpeg.dart';

/// The MJPEG stream parser (board /stream on port 81, NAS screen service /stream on port 8090).
void main() {
  List<int> part(List<int> body, {String boundary = 'kvmframe'}) => [
    ...ascii.encode('\r\n--$boundary\r\nContent-Type: image/jpeg\r\nContent-Length: ${body.length}\r\n\r\n'),
    ...body,
  ];

  Uint8List fakeJpeg(int n, int seed) =>
      Uint8List.fromList([0xFF, 0xD8, for (var i = 0; i < n; i++) (i * seed) & 0xFF]);

  test('frames come out whole, whatever the chunk sizes', () {
    final frames = [fakeJpeg(1000, 3), fakeJpeg(50, 7), fakeJpeg(300000, 11)];
    final body = [for (final f in frames) ...part(f)];
    for (final chunk in [1, 7, 4096, body.length]) {
      final got = <Uint8List>[];
      final p = MjpegParser(got.add);
      for (var i = 0; i < body.length; i += chunk) {
        p.add(body.sublist(i, i + chunk > body.length ? body.length : i + chunk));
      }
      expect(got.length, 3, reason: 'chunk $chunk');
      for (var i = 0; i < 3; i++) {
        expect(got[i], frames[i], reason: 'chunk $chunk, frame $i');
      }
    }
  });

  test('the NAS service format (boundary first, CRLF after the body) and any header case', () {
    final f1 = fakeJpeg(20, 5), f2 = fakeJpeg(30, 9);
    final body = [
      ...ascii.encode('--nasscreen\r\ncontent-type: image/jpeg\r\nCONTENT-LENGTH: ${f1.length}\r\n\r\n'),
      ...f1,
      ...ascii.encode('\r\n--nasscreen\r\nContent-Type: image/jpeg\r\nContent-Length: ${f2.length}\r\n\r\n'),
      ...f2,
      13,
      10,
    ];
    final got = <Uint8List>[];
    MjpegParser(got.add).add(body);
    expect(got, [f1, f2]);
  });

  test('a header without Content-Length is skipped', () {
    final f = fakeJpeg(10, 3);
    final got = <Uint8List>[];
    MjpegParser(got.add).add([...ascii.encode('garbage\r\n\r\n'), ...part(f)]);
    expect(got, [f]);
  });

  test('an absurd Content-Length does not eat memory', () {
    final got = <Uint8List>[];
    final p = MjpegParser(got.add)..add(ascii.encode('--x\r\nContent-Length: 999999999\r\n\r\n'));
    final f = fakeJpeg(10, 3);
    p.add(part(f));
    expect(got, [f]);
  });
}
