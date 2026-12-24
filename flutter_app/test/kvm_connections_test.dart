import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/app_settings.dart';
import 'package:home_nas/features/kvm/kvm_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The board's open-connection counts (/status "clients") and the homeowner's "close all" / "restart" commands.
void main() {
  test('/status "clients" = open connections on port 80 and port 81', () {
    expect(
      KvmStatus({
        'clients': [3, 1],
      }).clients,
      (3, 1),
    );
    expect(KvmStatus({}).clients, isNull, reason: 'older firmware does not report it');
  });

  test('first message on the input connection: the token, if there is one', () async {
    SharedPreferences.setMockInitialValues({});
    final c = KvmClient(await AppSettings.load());
    expect(c.tokenLine, isNull);
    await c.settings.update((s) => s.kvmToken = ' abc123 ');
    expect(c.tokenLine, 'a abc123');
  });

  group('commands through Firebase', () {
    late KvmClient c;
    late List<String> sent;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      c = KvmClient(await AppSettings.load());
      sent = [];
      c.controllerCommand = (action) async => sent.add(action);
    });

    test('close all connections', () async {
      final msg = await c.closeAllConnections();
      expect(sent, ['close_connections']);
      expect(msg, startsWith('Sent'));
    });

    test('restart the board', () async {
      final msg = await c.restartBoard();
      expect(sent, ['restart']);
      expect(msg, startsWith('Sent'));
    });

    test('a failed write is reported, not thrown', () async {
      c.controllerCommand = (_) async => throw Exception('permission denied');
      expect(await c.closeAllConnections(), contains('permission denied'));
    });

    test('without Firebase (not the homeowner) there is no restart', () async {
      c.controllerCommand = null;
      expect(await c.restartBoard(), contains('Only the homeowner'));
    });
  });
}
