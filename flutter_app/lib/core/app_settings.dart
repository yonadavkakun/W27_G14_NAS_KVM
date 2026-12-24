import 'dart:convert';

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

  /// CACHE_READ_TOKEN from the board's SECRETS.h (the file cache, read while the NAS is off). Empty = none.
  String cacheToken = '';

  /// The board's file cache (ESP32/nas_controller/nas_cache.h): on the video port.
  String get cacheBaseUrl => 'http://${kvmHost.trim()}:$kvmVideoPort';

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
  final Map<String, String> savedFilesAddresses = {};
  static const int agentPort = 8095;
  /// The NAS's Tailscale address (placeholder: put your own NAS's here, from `tailscale ip -4` on the NAS).
  static const String thinkCentreFilesUrl = 'http://100.64.0.10:$agentPort';
  static const String _retiredThinkCentreFilesUrl = 'http://100.64.0.11:$agentPort';

  /// Where to look for the NAS agent, best first ([firstReachableAgent] picks the first that answers):
  /// the NAS's address on the home network as the controller reports it ([reportedNasIp], /nas/status/nas_ip), then
  /// the address in the settings (Tailscale / Funnel, for outside the home), then the NAS IP setting.
  List<String> filesCandidates([String reportedNasIp = '']) {
    final out = <String>[];
    void add(String url) {
      if (url.isNotEmpty && !out.contains(url)) out.add(url);
    }

    final reported = reportedNasIp.trim() == '0.0.0.0' ? '' : reportedNasIp.trim();
    if (reported.isNotEmpty) add('http://$reported:$agentPort');
    add(filesUrl.trim());
    if (reported.isEmpty) add('http://${nasIp.trim()}:$agentPort');
    return out;
  }

  void _load() {
    final p = _prefs;
    kvmHost = p.getString('kvmHost') ?? kvmHost;
    kvmPort = p.getInt('kvmPort') ?? kvmPort;
    kvmVideoPort = p.getInt('kvmVideoPort') ?? kvmVideoPort;
    kvmToken = p.getString('kvmToken') ?? kvmToken;
    cacheToken = p.getString('cacheToken') ?? cacheToken;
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
    if (filesUrl.trim() == _retiredThinkCentreFilesUrl) filesUrl = thinkCentreFilesUrl;
    final savedAddresses = p.getString('savedFilesAddresses');
    if (savedAddresses != null) {
      savedFilesAddresses.addAll(Map<String, String>.from(jsonDecode(savedAddresses) as Map));
      savedFilesAddresses.remove(_retiredThinkCentreFilesUrl);
    }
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
      p.setString('cacheToken', cacheToken.trim()),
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
      p.setString('savedFilesAddresses', jsonEncode(savedFilesAddresses)),
    ]);
  }
}
