import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings kept on this phone (not in Firebase): addresses of the boards and the NAS, KVM preferences.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._prefs) {
    _load();
  }

  static Future<AppSettings> load() async => AppSettings._(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  // KVM board (Freenove ESP32-S3 CAM)
  String kvmHost = 'nas-kvm.local';
  int kvmPort = 80;
  int kvmVideoPort = 81;
  String kvmToken = '';

  // KVM preferences
  bool trackpadMode = false; // false = tap where you want to click; true = drag like a laptop trackpad
  double trackpadSpeed = 1.5;
  bool captureHardwareKeyboard = true;

  // KVM video
  /// Where the picture comes from: 'auto' = the NAS's own screen while Linux runs (sharp, fast), otherwise the
  /// board's camera; 'camera' = always the camera; 'nas' = always the NAS screen.
  String videoSource = 'auto';

  /// true = MJPEG stream (more FPS); false = one frame at a time (never lags behind on a slow network).
  /// The web version always uses one frame at a time (a browser can't read a stream through package:http).
  bool videoStream = true;

  /// Port of the NAS screen service (NAS/screen_stream on the NAS).
  int nasScreenPort = 8090;

  // NAS (Lenovo M93p)
  String nasIp = '192.168.1.100';
  String nasMac = '';
  String broadcastAddress = '255.255.255.255';
  String shareName = 'family';

  /// The NAS agent's file API (NAS/agent). Empty = automatic: `http://<NAS IP>:8095` on the home network, with the
  /// NAS IP the controller reports in Firebase. From outside, the Funnel address (`https://<nas>.<tailnet>.ts.net`).
  String filesUrl = '';
  static const int agentPort = 8095;

  /// The address the Files screen uses. [reportedNasIp] = /nas/status/nas_ip from the controller, if known.
  String filesBaseUrl([String reportedNasIp = '']) {
    if (filesUrl.trim().isNotEmpty) return filesUrl.trim();
    final ip = reportedNasIp.isNotEmpty && reportedNasIp != '0.0.0.0' ? reportedNasIp : nasIp;
    return 'http://$ip:$agentPort';
  }

  void _load() {
    final p = _prefs;
    kvmHost = p.getString('kvmHost') ?? kvmHost;
    kvmPort = p.getInt('kvmPort') ?? kvmPort;
    kvmVideoPort = p.getInt('kvmVideoPort') ?? kvmVideoPort;
    kvmToken = p.getString('kvmToken') ?? kvmToken;
    trackpadMode = p.getBool('trackpadMode') ?? trackpadMode;
    trackpadSpeed = p.getDouble('trackpadSpeed') ?? trackpadSpeed;
    captureHardwareKeyboard = p.getBool('captureHardwareKeyboard') ?? captureHardwareKeyboard;
    videoSource = p.getString('videoSource') ?? videoSource;
    videoStream = p.getBool('videoStream') ?? videoStream;
    nasScreenPort = p.getInt('nasScreenPort') ?? nasScreenPort;
    nasIp = p.getString('nasIp') ?? nasIp;
    nasMac = p.getString('nasMac') ?? nasMac;
    broadcastAddress = p.getString('broadcastAddress') ?? broadcastAddress;
    shareName = p.getString('shareName') ?? shareName;
    filesUrl = p.getString('filesUrl') ?? filesUrl;
  }

  /// Change one or more settings, then save and notify listeners.
  Future<void> update(void Function(AppSettings s) change) async {
    change(this);
    notifyListeners();
    final p = _prefs;
    await Future.wait([
      p.setString('kvmHost', kvmHost.trim()),
      p.setInt('kvmPort', kvmPort),
      p.setInt('kvmVideoPort', kvmVideoPort),
      p.setString('kvmToken', kvmToken),
      p.setBool('trackpadMode', trackpadMode),
      p.setDouble('trackpadSpeed', trackpadSpeed),
      p.setBool('captureHardwareKeyboard', captureHardwareKeyboard),
      p.setString('videoSource', videoSource),
      p.setBool('videoStream', videoStream),
      p.setInt('nasScreenPort', nasScreenPort),
      p.setString('nasIp', nasIp.trim()),
      p.setString('nasMac', nasMac.trim()),
      p.setString('broadcastAddress', broadcastAddress.trim()),
      p.setString('shareName', shareName.trim()),
      p.setString('filesUrl', filesUrl.trim()),
    ]);
  }
}
