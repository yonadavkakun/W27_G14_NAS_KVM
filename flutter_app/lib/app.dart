import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/app_settings.dart';
import 'core/firebase_service.dart';
import 'features/auth/login_screen.dart';
import 'features/files/files_screen.dart';
import 'features/home/home_screen.dart';
import 'features/kvm/kvm_client.dart';
import 'features/kvm/kvm_screen.dart';
import 'features/nas/nas_screen.dart';
import 'features/power/power_screen.dart';
import 'features/settings/settings_screen.dart';

/// One app for the whole project. Each part (KVM, power, NAS, and later more) is a tab.
class HomeNasApp extends StatelessWidget {
  const HomeNasApp({super.key, required this.settings, required this.firebase, required this.kvm});
  final AppSettings settings;
  final FirebaseService firebase;
  final KvmClient kvm;

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2F6FDE), brightness: b),
      useMaterial3: true,
    );
    return MaterialApp(
      title: 'Home NAS',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: ListenableBuilder(
        listenable: firebase,
        builder: (context, _) {
          if (firebase.configured) {
            if (firebase.user == null) return LoginScreen(firebase: firebase);
            if (!firebase.isApproved) return PendingScreen(firebase: firebase);
          }
          return AppShell(settings: settings, firebase: firebase, kvm: kvm);
        },
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.settings, required this.firebase, required this.kvm});
  final AppSettings settings;
  final FirebaseService firebase;
  final KvmClient kvm;

  @override
  State<AppShell> createState() => _AppShellState();
}

enum AppTab { home, kvm, power, files, nas }

class _AppShellState extends State<AppShell> {
  AppTab _tab = AppTab.home;
  final _kvmFullscreen = ValueNotifier(false);
  StreamSubscription<String>? _tokenSub;
  bool? _subscribedAsHomeowner;

  /// The KVM is for the homeowner only (family members get power, files and the NAS tab). Without Firebase
  /// (local mode) there are no roles, so it's shown.
  bool get _kvmAllowed => !widget.firebase.configured || widget.firebase.isHomeowner;

  List<AppTab> get _tabs => [
    for (final t in AppTab.values)
      if (t != AppTab.kvm || _kvmAllowed) t,
  ];

  @override
  void initState() {
    super.initState();
    widget.firebase.addListener(_onFirebase);
    _onFirebase();
  }

  /// The homeowner's app loads the KVM token from Firebase (/admin/kvm_token), so it's entered only once.
  void _onFirebase() {
    final fb = widget.firebase;
    final homeowner = fb.configured && fb.isHomeowner;
    if (homeowner == _subscribedAsHomeowner) return;
    _subscribedAsHomeowner = homeowner;
    _tokenSub?.cancel();
    _tokenSub = null;
    if (homeowner) {
      _tokenSub = fb.kvmToken().listen((t) {
        if (t.isNotEmpty && t != widget.settings.kvmToken) {
          widget.settings.update((s) => s.kvmToken = t);
          widget.kvm.reconnect();
        }
      }, onError: (Object e) => debugPrint('admin/kvm_token: $e'));
    } else if (fb.configured && _tab == AppTab.kvm) {
      setState(() => _tab = AppTab.home);
    }
  }

  @override
  void dispose() {
    widget.firebase.removeListener(_onFirebase);
    _tokenSub?.cancel();
    _kvmFullscreen.dispose();
    super.dispose();
  }

  void _openSettings() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(settings: widget.settings, firebase: widget.firebase, kvm: widget.kvm),
    ),
  );

  static const _destinations = {
    AppTab.home: NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
    AppTab.kvm: NavigationDestination(
      icon: Icon(Icons.desktop_windows_outlined),
      selectedIcon: Icon(Icons.desktop_windows),
      label: 'KVM',
    ),
    AppTab.power: NavigationDestination(
      icon: Icon(Icons.power_settings_new_outlined),
      selectedIcon: Icon(Icons.power_settings_new),
      label: 'Power',
    ),
    AppTab.files: NavigationDestination(
      icon: Icon(Icons.folder_outlined),
      selectedIcon: Icon(Icons.folder),
      label: 'Files',
    ),
    AppTab.nas: NavigationDestination(
      icon: Icon(Icons.folder_shared_outlined),
      selectedIcon: Icon(Icons.folder_shared),
      label: 'NAS',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs;
    final tab = tabs.contains(_tab) ? _tab : AppTab.home;
    final page = switch (tab) {
      AppTab.home => HomeScreen(
        firebase: widget.firebase,
        kvmAllowed: _kvmAllowed,
        onOpen: (t) => setState(() => _tab = t),
        onSettings: _openSettings,
      ),
      AppTab.kvm => KvmScreen(client: widget.kvm, settings: widget.settings, fullscreen: _kvmFullscreen),
      AppTab.power => PowerScreen(firebase: widget.firebase, settings: widget.settings, kvm: widget.kvm),
      AppTab.files => FilesScreen(firebase: widget.firebase, settings: widget.settings),
      AppTab.nas => NasScreen(firebase: widget.firebase, settings: widget.settings),
    };
    return ValueListenableBuilder<bool>(
      valueListenable: _kvmFullscreen,
      builder: (context, full, _) => Scaffold(
        body: page,
        bottomNavigationBar: full && tab == AppTab.kvm
            ? null
            : NavigationBar(
                selectedIndex: tabs.indexOf(tab),
                onDestinationSelected: (i) => setState(() => _tab = tabs[i]),
                destinations: [for (final t in tabs) _destinations[t]!],
              ),
      ),
    );
  }
}
