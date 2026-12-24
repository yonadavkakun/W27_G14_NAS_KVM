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
  final kvm = KvmClient(settings);
  runApp(HomeNasApp(settings: settings, firebase: firebase, kvm: kvm));
}
