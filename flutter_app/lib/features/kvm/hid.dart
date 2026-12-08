import 'package:flutter/services.dart';

/// USB HID keyboard usages (usage page 0x07) – what the KVM board sends to the computer.
abstract final class Hid {
  static const a = 0x04;
  static const enter = 0x28, esc = 0x29, backspace = 0x2A, tab = 0x2B, space = 0x2C;
  static const capsLock = 0x39, printScreen = 0x46, scrollLock = 0x47, pause = 0x48;
  static const insert = 0x49, home = 0x4A, pageUp = 0x4B, delete = 0x4C, end = 0x4D, pageDown = 0x4E;
  static const right = 0x4F, left = 0x50, down = 0x51, up = 0x52;
  static const menu = 0x65;

  static const lCtrl = 0xE0, lShift = 0xE1, lAlt = 0xE2, lGui = 0xE3;
  static const rCtrl = 0xE4, rShift = 0xE5, rAlt = 0xE6, rGui = 0xE7;

  /// Magic SysRq is Alt + PrintScreen (+ a letter) on Linux.
  static const sysRq = printScreen;

  /// F1..F12
  static int f(int n) {
    assert(n >= 1 && n <= 12);
    return 0x39 + n;
  }

  /// Letter a..z (either case) -> usage.
  static int letter(String ch) => a + ch.toLowerCase().codeUnitAt(0) - 0x61;

  static bool isModifier(int usage) => usage >= 0xE0 && usage <= 0xE7;

  /// Keys the board accepts.
  static bool isValid(int usage) => (usage >= 0x04 && usage < 0xA5) || isModifier(usage);

  static const _digits = '1234567890';
  static const _shiftedDigits = '!@#\$%^&*()';
  static const _symbols = {
    ' ': (space, false),
    '-': (0x2D, false),
    '_': (0x2D, true),
    '=': (0x2E, false),
    '+': (0x2E, true),
    '[': (0x2F, false),
    '{': (0x2F, true),
    ']': (0x30, false),
    '}': (0x30, true),
    '\\': (0x31, false),
    '|': (0x31, true),
    ';': (0x33, false),
    ':': (0x33, true),
    "'": (0x34, false),
    '"': (0x34, true),
    '`': (0x35, false),
    '~': (0x35, true),
    ',': (0x36, false),
    '<': (0x36, true),
    '.': (0x37, false),
    '>': (0x37, true),
    '/': (0x38, false),
    '?': (0x38, true),
    '\n': (enter, false),
    '\t': (tab, false),
  };

  /// A character on a US keyboard layout -> (usage, needs Shift). Null for characters a US keyboard
  /// can't type (e.g. Hebrew letters).
  static (int, bool)? fromChar(String ch) {
    if (ch.length != 1) return null;
    final c = ch.codeUnitAt(0);
    if (c >= 0x61 && c <= 0x7A) return (a + c - 0x61, false);
    if (c >= 0x41 && c <= 0x5A) return (a + c - 0x41, true);
    final d = _digits.indexOf(ch);
    if (d >= 0) return (0x1E + d, false);
    final sd = _shiftedDigits.indexOf(ch);
    if (sd >= 0) return (0x1E + sd, true);
    return _symbols[ch];
  }

  /// A physical key of this device's keyboard -> usage. Flutter already knows the USB HID code of each
  /// physical key, so the computer sees the same key position whatever layout this device uses.
  static int? fromPhysicalKey(PhysicalKeyboardKey key) {
    final u = key.usbHidUsage;
    if ((u >> 16) != 0x07) return null;
    final usage = u & 0xFFFF;
    return isValid(usage) ? usage : null;
  }

  static String modifierName(int usage) => switch (usage) {
    lCtrl || rCtrl => 'Ctrl',
    lShift || rShift => 'Shift',
    lAlt => 'Alt',
    rAlt => 'AltGr',
    lGui || rGui => 'Win',
    _ => '?',
  };
}
