import 'dart:typed_data';

/// A web browser can't send UDP broadcasts or open raw TCP sockets.
const bool canUseSockets = false;

Future<void> sendUdpBroadcast(Uint8List packet, String broadcastAddress) =>
    Future.error(UnsupportedError('Wake-on-LAN from a web browser is not possible; use the phone app.'));

Future<bool> tcpReachable(String host, int port, {Duration timeout = const Duration(seconds: 2)}) async => false;
