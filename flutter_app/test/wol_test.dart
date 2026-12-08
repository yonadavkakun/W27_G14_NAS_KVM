import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/net/wol.dart';

void main() {
  test('parses MAC addresses', () {
    expect(parseMac('aa:bb:cc:dd:ee:ff'), [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);
    expect(parseMac('AA-BB-CC-DD-EE-01'), [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0x01]);
    expect(parseMac('aabbccddeeff'), isNotNull);
    expect(parseMac('aa:bb:cc'), isNull);
    expect(parseMac('zz:bb:cc:dd:ee:ff'), isNull);
  });

  test('magic packet = 6 x FF + 16 x MAC', () {
    final mac = parseMac('01:02:03:04:05:06')!;
    final p = magicPacket(mac);
    expect(p.length, 102);
    expect(p.sublist(0, 6), List.filled(6, 0xFF));
    for (var i = 0; i < 16; i++) {
      expect(p.sublist(6 + i * 6, 12 + i * 6), mac);
    }
  });
}
