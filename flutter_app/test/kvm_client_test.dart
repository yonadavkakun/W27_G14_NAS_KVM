import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/app_settings.dart';
import 'package:home_nas/features/kvm/hid.dart';
import 'package:home_nas/features/kvm/kvm_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Checks the exact commands the app sends to the board (the WebSocket protocol in nas_controller.ino).
void main() {
  late KvmClient c;
  late List<String> sent;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    c = KvmClient(await AppSettings.load());
    sent = [];
    c.debugSink = (m) => sent.addAll(m.split('\n'));
  });

  Future<void> flush() => Future<void>.delayed(Duration.zero);

  test('a key stays down until released', () async {
    c.pressKey(Hid.up);
    await flush();
    expect(sent, ['d ${Hid.up}']);
    c.releaseKey(Hid.up);
    await flush();
    expect(sent, ['d ${Hid.up}', 'u ${Hid.up}']);
  });

  test('one-shot Ctrl applies to the next key only', () async {
    c.tapModifier(Hid.lCtrl);
    expect(c.mods[Hid.lCtrl], ModState.once);
    c.tapKey(Hid.letter('c'));
    c.tapKey(Hid.letter('c'));
    await flush();
    expect(sent, ['d 224', 'd 6', 'u 6', 'u 224', 'd 6', 'u 6']);
    expect(c.mods[Hid.lCtrl], ModState.off);
  });

  test('locked Shift is held on the computer until tapped again', () async {
    c.lockModifier(Hid.lShift);
    c.click(MouseButton.left);
    c.tapModifier(Hid.lShift);
    await flush();
    expect(sent, ['d 225', 'c 1 1', 'u 225']);
  });

  test('text is sent in runs; Enter and Tab as keys; Hebrew skipped', () async {
    final skipped = c.typeText('ls -la\nשלום\tx');
    await flush();
    expect(skipped, 4);
    expect(sent, ['t ls -la', 'd 40', 'u 40', 'd 43', 'u 43', 't x']);
  });

  test('with a modifier active, typed characters become key presses', () async {
    c.tapModifier(Hid.lAlt);
    c.typeText('T');
    await flush();
    expect(sent, ['d 225', 'd 226', 'd 23', 'u 23', 'u 226', 'u 225']);
  });

  test('combo presses in order and releases in reverse', () async {
    c.combo([Hid.lCtrl, Hid.lAlt, Hid.delete]);
    await flush();
    expect(sent, ['d 224', 'd 226', 'd 76', 'u 76', 'u 226', 'u 224']);
  });

  test('pointer moves are coalesced but never reordered with other input', () async {
    c.moveImage(10, 10);
    c.moveImage(20, 20);
    c.moveImage(30, 30);
    c.click(MouseButton.left);
    await flush();
    expect(sent, ['m 10 10', 'm 30 30', 'c 1 1']);
  });

  test('wheel, buttons, release all', () async {
    c.wheel(3, -1);
    c.setButtons(MouseButton.left);
    c.releaseAll();
    await flush();
    expect(sent, ['w 3 -1', 'b 1', 'r']);
    expect(c.heldButtons, 0);
  });

  test('magic SysRq', () async {
    c.sysRq('b');
    await flush();
    expect(sent, ['d 226', 'd 70', 'd 5', 'u 5', 'u 70', 'u 226']);
  });

  test('trackpad: relative moves are summed, remainders kept, never reordered', () async {
    c.moveRelative(3.5, -1.2);
    c.moveRelative(3.5, -1.2);
    c.moveRelative(3.5, -1.2);
    c.click(MouseButton.left);
    await flush();
    // first move goes out at once; the next two are summed (7.0, -2.4 -> 7, -2; 0.4 kept)
    expect(sent, ['R 3 -1', 'R 7 -2', 'c 1 1']);
  });

  test('switching to trackpad mode selects the relative mouse on the board', () async {
    await c.settings.update((s) => s.trackpadMode = true);
    await c.settings.update((s) => s.trackpadMode = false);
    await flush();
    expect(sent, ['T r', 'T a']);
  });

  test('the trackpad under the picture switches to the relative mouse once, settings changes do not undo it', () async {
    c.useTrackpadMouse();
    c.useTrackpadMouse();
    await c.settings.update((s) => s.trackpadSpeed = 2);
    await flush();
    expect(sent, ['T r']);
    await c.settings.update((s) => s.trackpadMode = true); // already relative: nothing to send
    await c.settings.update((s) => s.trackpadMode = false);
    await flush();
    expect(sent, ['T r', 'T a']);
  });

  test('the NAS screen uses the address the board reports, else the setting', () async {
    await c.settings.update((s) => s.nasIp = '192.168.1.100');
    expect(c.nasHost, '192.168.1.100');
    c.reportedNasIp = '0.0.0.0'; // the board doesn't know it yet
    expect(c.nasHost, '192.168.1.100');
    c.reportedNasIp = '192.168.1.95';
    expect(c.nasHost, '192.168.1.95');
  });

  test('the board address: the one in Firebase with the default name, a typed IP always wins', () async {
    expect(c.host, 'nas-kvm.local'); // nothing reported yet
    c.setReportedBoardIp('192.168.1.169');
    expect(c.host, '192.168.1.169');
    c.setReportedBoardIp('0.0.0.0'); // not a real address: back to the name
    expect(c.host, 'nas-kvm.local');
    c.setReportedBoardIp('192.168.1.169');
    await c.settings.update((s) => s.kvmHost = '192.168.1.50'); // e.g. a mock board
    expect(c.host, '192.168.1.50');
    await c.settings.update((s) => s.kvmHost = '');
    expect(c.host, '192.168.1.169');
  });

  group('video source', () {
    test('auto: the NAS screen when it is capturing, else the camera', () {
      expect(c.settings.videoSource, 'auto');
      expect(c.wantedSource, VideoSource.camera);
      c.nasScreen = NasScreenStatus({'ok': true, 'width': 1280, 'height': 720});
      expect(c.wantedSource, VideoSource.nasScreen);
      c.nasScreen = NasScreenStatus({'ok': false});
      expect(c.wantedSource, VideoSource.camera);
    });

    test('calibration forces the camera; "camera" setting ignores the NAS screen', () async {
      c.nasScreen = NasScreenStatus({'ok': true, 'width': 1280, 'height': 720});
      c.forceCamera = true;
      expect(c.wantedSource, VideoSource.camera);
      c.forceCamera = false;
      await c.settings.update((s) => s.videoSource = 'camera');
      expect(c.wantedSource, VideoSource.camera);
    });

    test('NAS screen aspect comes from its size', () {
      expect(NasScreenStatus({'width': 1280, 'height': 1024}).aspect, 1.25);
    });
  });
}
