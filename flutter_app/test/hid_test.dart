import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/features/kvm/hid.dart';

void main() {
  test('US layout characters', () {
    expect(Hid.fromChar('a'), (0x04, false));
    expect(Hid.fromChar('Z'), (0x1D, true));
    expect(Hid.fromChar('1'), (0x1E, false));
    expect(Hid.fromChar('0'), (0x27, false));
    expect(Hid.fromChar('!'), (0x1E, true));
    expect(Hid.fromChar(')'), (0x27, true));
    expect(Hid.fromChar('?'), (0x38, true));
    expect(Hid.fromChar(' '), (Hid.space, false));
    expect(Hid.fromChar('\n'), (Hid.enter, false));
    expect(Hid.fromChar('א'), isNull, reason: 'Hebrew cannot be typed with US key codes');
  });

  test('physical keys map to their USB HID usage', () {
    expect(Hid.fromPhysicalKey(PhysicalKeyboardKey.keyA), 0x04);
    expect(Hid.fromPhysicalKey(PhysicalKeyboardKey.controlLeft), Hid.lCtrl);
    expect(Hid.fromPhysicalKey(PhysicalKeyboardKey.f12), Hid.f(12));
    expect(Hid.fromPhysicalKey(PhysicalKeyboardKey.arrowUp), Hid.up);
    expect(Hid.fromPhysicalKey(PhysicalKeyboardKey.printScreen), Hid.sysRq);
  });

  test('F keys and letters', () {
    expect(Hid.f(1), 0x3A);
    expect(Hid.letter('B'), 0x05);
  });
}
