import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/app_settings.dart';
import 'package:home_nas/features/files/network_drive_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Tailscale addresses', () {
    expect(isTailscaleHost('100.64.0.10'), isTrue);
    expect(isTailscaleHost('nas.tail1234.ts.net'), isTrue);
    expect(isTailscaleHost('100.200.1.1'), isFalse); // outside 100.64.0.0/10
    expect(isTailscaleHost('192.168.1.95'), isFalse);
    expect(isTailscaleHost(''), isFalse);
  });

  test('network drive candidates: the reported home address first, then Tailscale', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await AppSettings.load();
    s.nasIp = '192.168.1.100';
    final tailscale = Uri.parse(AppSettings.thinkCentreFilesUrl).host;
    expect(networkDriveCandidates(s, '192.168.1.95'), ['192.168.1.95', tailscale]);
    expect(networkDriveCandidates(s, '0.0.0.0'), ['192.168.1.100', tailscale]); // not reported yet
    s.filesUrl = 'http://100.99.1.2:8095'; // a Tailscale files address in the settings
    expect(networkDriveCandidates(s, '192.168.1.95'), ['192.168.1.95', '100.99.1.2']);
  });

  test('one address: the first that answers', () async {
    Future<bool> Function(String) up(Set<String> hosts) =>
        (h) async => hosts.contains(h);
    expect(await firstAnswering(['10.0.0.5', '100.64.0.9'], up({'10.0.0.5', '100.64.0.9'})), '10.0.0.5');
    expect(await firstAnswering(['10.0.0.5', '100.64.0.9'], up({'100.64.0.9'})), '100.64.0.9');
    expect(await firstAnswering(['10.0.0.5', '100.64.0.9'], up({})), isNull);
  });
}
