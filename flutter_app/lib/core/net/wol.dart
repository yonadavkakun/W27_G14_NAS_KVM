import 'dart:typed_data';

export 'net_stub.dart' if (dart.library.io) 'net_io.dart';

/// Parses "AA:BB:CC:DD:EE:FF" (or with '-' / no separators). Null if invalid.
Uint8List? parseMac(String mac) {
  final hex = mac.trim().replaceAll(RegExp(r'[:\-. ]'), '');
  if (!RegExp(r'^[0-9a-fA-F]{12}$').hasMatch(hex)) return null;
  return Uint8List.fromList([for (var i = 0; i < 12; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
}

/// Wake-on-LAN magic packet: 6 × 0xFF, then the MAC address 16 times (102 bytes).
Uint8List magicPacket(Uint8List mac) {
  assert(mac.length == 6);
  final p = Uint8List(102);
  p.fillRange(0, 6, 0xFF);
  for (var i = 0; i < 16; i++) {
    p.setRange(6 + i * 6, 12 + i * 6, mac);
  }
  return p;
}
