import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/app_settings.dart';
import 'core/firebase_service.dart';
import 'features/kvm/kvm_client.dart';

/// `--dart-define=LOCAL_ONLY=true`: skip Firebase (no sign-in) – for development against tool/mock_board.dart.
const localOnly = bool.fromEnvironment('LOCAL_ONLY');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await AppSettings.load();
  final firebase = FirebaseService();
  if (!localOnly) await firebase.init(); // the app still runs if Firebase isn't configured yet
  final kvm = KvmClient(settings)
    // Shown to the others when someone tries to use the KVM at the same time
    ..userName = () {
      final name = firebase.userName.trim();
      final device = kIsWeb ? 'web' : defaultTargetPlatform.name;
      return '${name.isEmpty ? 'someone' : name} ($device)';
    };
  runApp(HomeNasApp(settings: settings, firebase: firebase, kvm: kvm));
}
