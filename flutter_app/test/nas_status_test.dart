import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/firebase_service.dart';

/// /nas/status as the controller (ESP32/nas_controller/nas_power.h) writes it.
void main() {
  test('waking, with seconds since the packet', () {
    final s = NasStatus.fromJson({'state': 'waking', 'nas_ip': '10.0.0.5', 'since_wake_s': 12});
    expect(s.state, NasState.waking);
    expect(s.ip, '10.0.0.5');
    expect(s.message, contains('12 s'));
  });

  test('on = ready, with the boot time', () {
    final s = NasStatus.fromJson({'state': 'on', 'last_boot_s': 41});
    expect(s.state, NasState.ready);
    expect(s.message, contains('41 s'));
  });

  test('no_response and unknown NAS address', () {
    final s = NasStatus.fromJson({'state': 'no_response', 'nas_ip': '0.0.0.0', 'since_wake_s': 180});
    expect(s.state, NasState.noResponse);
    expect(s.message, contains("doesn't know the NAS address"));
  });

  test("the controller's own address (brain_ip)", () {
    expect(NasStatus.fromJson({'state': 'off', 'brain_ip': '192.168.1.169'}).brainIp, '192.168.1.169');
    expect(NasStatus.fromJson({'state': 'off', 'brain_ip': '0.0.0.0'}).brainIp, '');
    expect(NasStatus.fromJson({'state': 'off'}).brainIp, '');
  });

  test('an old "updated" means the controller is offline', () {
    final old = DateTime.now().subtract(const Duration(minutes: 5)).millisecondsSinceEpoch;
    final fresh = DateTime.now().millisecondsSinceEpoch;
    expect(NasStatus.fromJson({'state': 'off', 'updated': old}).controllerOffline, isTrue);
    expect(NasStatus.fromJson({'state': 'off', 'updated': fresh}).controllerOffline, isFalse);
  });

  test('nothing written yet', () {
    expect(NasStatus.fromJson(null).state, NasState.unknown);
  });
}
