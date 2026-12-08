import 'dart:io';
import 'dart:typed_data';

/// True where this device can send raw UDP / open TCP sockets (phones, desktop – not a web browser).
const bool canUseSockets = true;

/// Sends a Wake-on-LAN packet as a UDP broadcast (ports 9 and 7) from this device.
Future<void> sendUdpBroadcast(Uint8List packet, String broadcastAddress) async {
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  try {
    socket.broadcastEnabled = true;
    final to = InternetAddress(broadcastAddress);
    for (final port in const [9, 7]) {
      socket.send(packet, to, port);
    }
  } finally {
    socket.close();
  }
}

/// True if a TCP connection to host:port opens within [timeout] (e.g. Samba on 445).
Future<bool> tcpReachable(String host, int port, {Duration timeout = const Duration(seconds: 2)}) async {
  try {
    final s = await Socket.connect(host, port, timeout: timeout);
    s.destroy();
    return true;
  } catch (_) {
    return false;
  }
}
