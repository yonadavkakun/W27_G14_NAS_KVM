import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

import '../firebase_options.dart';

/// User roles, stored at `/users/<uid>/role` in the Realtime Database.
enum Role { homeowner, family, pending, blocked, device, unknown }

Role roleFrom(Object? value) => Role.values.firstWhere((r) => r.name == value, orElse: () => Role.unknown);

/// Firebase: sign-in, the user's role, and the shared NAS state / commands / log.
///
/// The app also works without Firebase (before `flutterfire configure` was run): then [configured] is false,
/// sign-in is skipped and only the local features work (KVM, Wake-on-LAN from this phone).
///
/// Realtime Database layout (rules: firebase/database.rules.json):
/// ```
///   /owner                 uid of the first homeowner (set once, on the first sign-up)
///   /admin/kvm_token       the KVM board's access token (KVM_TOKEN in SECRETS.h); homeowner only
///   /users/<uid>           {name, email, role}
///   /nas/command           {action: wake, by, byName, at}   written by the app; the controller (S3) wakes the NAS
///                          and deletes it
///   /nas/last_command      {action, result: sent|already_on|error, at}   written by the controller
///   /nas/status            {state: off|waking|on|no_response, nas_ip, since_wake_s, last_boot_s, brain_ip, rssi,
///                          updated}   written by the controller on every change and every 60 s
/// ```
class FirebaseService extends ChangeNotifier {
  bool configured = false;
  String? initError;
  User? user;
  Role role = Role.unknown;
  String userName = '';

  StreamSubscription<User?>? _authSub;
  StreamSubscription<DatabaseEvent>? _userSub;

  Future<void> init() async {
    try {
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
      configured = true;
    } catch (e) {
      configured = false;
      initError = e.toString();
      debugPrint('Firebase not available: $e');
      return;
    }
    _authSub = FirebaseAuth.instance.authStateChanges().listen(_onUser);
  }

  DatabaseReference get db => FirebaseDatabase.instance.ref();

  void _onUser(User? u) {
    user = u;
    _userSub?.cancel();
    _userSub = null;
    role = Role.unknown;
    if (u != null) {
      _userSub = db
          .child('users/${u.uid}')
          .onValue
          .listen(
            (e) {
              final v = e.snapshot.value;
              if (v is Map) {
                role = roleFrom(v['role']);
                userName = (v['name'] ?? u.email ?? '').toString();
              } else {
                role = Role.unknown;
              }
              notifyListeners();
            },
            onError: (Object e) {
              debugPrint('users/${u.uid}: $e');
              role = Role.unknown;
              notifyListeners();
            },
          );
    }
    notifyListeners();
  }

  bool get isApproved => role == Role.homeowner || role == Role.family;
  bool get isHomeowner => role == Role.homeowner;

  Future<void> signIn(String email, String password) =>
      FirebaseAuth.instance.signInWithEmailAndPassword(email: email.trim(), password: password);

  /// Creates the account. The very first account becomes the homeowner; later ones wait for approval.
  Future<void> signUp(String name, String email, String password) async {
    final cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(email: email.trim(), password: password);
    final uid = cred.user!.uid;
    final record = {'name': name.trim(), 'email': email.trim()};
    try {
      // Succeeds only if nobody claimed /owner yet (enforced by the database rules).
      await db.update({
        'owner': uid,
        'users/$uid': {...record, 'role': Role.homeowner.name},
      });
    } catch (_) {
      await db.child('users/$uid').set({...record, 'role': Role.pending.name});
    }
  }

  Future<void> createMissingProfile() async {
    final u = user;
    if (u == null) return;
    await db.child('users/${u.uid}').set({
      'name': u.email ?? 'user',
      'email': u.email ?? '',
      'role': Role.pending.name,
    });
  }

  /// The signed-in user's ID token, for the NAS agent (Firebase refreshes it when it is about to expire).
  Future<String?> idToken() async => FirebaseAuth.instance.currentUser?.getIdToken();

  Future<void> signOut() => FirebaseAuth.instance.signOut();

  // ---------- NAS power ----------
  Stream<NasStatus> nasStatus() => db.child('nas/status').onValue.map((e) => NasStatus.fromJson(e.snapshot.value));

  /// Ask the controller (from anywhere) to wake the NAS. It deletes the command when done.
  Future<void> wakeNas() =>
      db.child('nas/command').set({'action': 'wake', 'by': user?.uid, 'byName': userName, 'at': ServerValue.timestamp});

  /// Homeowner only (database rules): "close_connections" (the board closes every KVM connection: apps, browser
  /// tabs, video viewers) or "restart" (the board restarts). Goes through Firebase, so it works from anywhere and
  /// even when the board accepts no new connections on the local network.
  Future<void> controllerCommand(String action) =>
      db.child('nas/command').set({'action': action, 'by': user?.uid, 'byName': userName, 'at': ServerValue.timestamp});

  /// The controller's answer to the last command.
  Stream<LogEntry?> lastCommand() => db
      .child('nas/last_command')
      .onValue
      .map((e) => e.snapshot.value == null ? null : LogEntry.fromJson(e.snapshot.value));

  // ---------- KVM access token (homeowner only) ----------
  /// /admin/kvm_token: the board's KVM_TOKEN. Only the homeowner can read it (database rules), so only the
  /// homeowner's app can use the KVM.
  Stream<String> kvmToken() => db.child('admin/kvm_token').onValue.map((e) => (e.snapshot.value ?? '').toString());

  Future<void> setKvmToken(String token) => db.child('admin/kvm_token').set(token.isEmpty ? null : token);

  // ---------- Users (homeowner only) ----------
  Stream<List<AppUser>> users() =>
      db.child('users').onValue.map((e) => [for (final c in e.snapshot.children) AppUser.fromJson(c.key!, c.value)]);

  Future<void> setRole(String uid, Role r) => db.child('users/$uid/role').set(r.name);

  @override
  void dispose() {
    _authSub?.cancel();
    _userSub?.cancel();
    super.dispose();
  }
}

enum NasState { off, waking, ready, shuttingDown, noResponse, error, unknown }

NasState nasStateFrom(Object? v) => switch (v) {
  'off' => NasState.off,
  'waking' || 'starting' => NasState.waking,
  'ready' || 'on' => NasState.ready,
  'shutting_down' => NasState.shuttingDown,
  'no_response' => NasState.noResponse,
  'error' => NasState.error,
  _ => NasState.unknown,
};

/// /nas/status written by the controller (or /nas/status on the controller itself, on the local network).
class NasStatus {
  NasStatus(this.state, this.updatedAt, this.message, this.ip, {this.controllerOffline = false, this.brainIp = ''});
  final NasState state;
  final DateTime? updatedAt;
  final String message;
  final String ip;

  /// The controller's own address on the home network (brain_ip); '' if it didn't report one.
  final String brainIp;

  /// The controller hasn't written for more than 2.5 minutes (it writes at least every 60 s).
  final bool controllerOffline;

  static NasStatus fromJson(Object? v) {
    if (v is! Map) return NasStatus(NasState.unknown, null, '', '');
    final s = nasStateFrom(v['state']);
    final t = v['updated'] ?? v['updatedAt'];
    final updated = t is int ? DateTime.fromMillisecondsSinceEpoch(t) : null;
    final sinceWake = (v['since_wake_s'] as num?)?.toInt() ?? 0;
    final lastBoot = (v['last_boot_s'] as num?)?.toInt() ?? 0;
    final ip = (v['nas_ip'] ?? v['ip'] ?? '').toString();
    final message = [
      if (s == NasState.waking) '$sinceWake s since the Wake-on-LAN packet',
      if (s == NasState.ready && lastBoot > 0) 'Came up $lastBoot s after the packet',
      if (s == NasState.noResponse) 'No answer $sinceWake s after the packet',
      if (ip == '0.0.0.0') 'The controller doesn\'t know the NAS address yet',
      if ((v['message'] ?? '').toString().isNotEmpty) v['message'].toString(),
    ].join(' · ');
    final offline = updated != null && DateTime.now().difference(updated) > const Duration(seconds: 150);
    final brain = (v['brain_ip'] ?? '').toString();
    return NasStatus(s, updated, message, ip, controllerOffline: offline, brainIp: brain == '0.0.0.0' ? '' : brain);
  }
}

class LogEntry {
  LogEntry(this.event, this.by, this.at, this.message);
  final String event;
  final String by;
  final DateTime? at;
  final String message;

  static LogEntry fromJson(Object? v) {
    final m = v is Map ? v : const {};
    final t = m['at'];
    return LogEntry(
      [m['event'] ?? m['action'] ?? m['type'] ?? '', if (m['result'] != null) m['result']].join(': '),
      (m['byName'] ?? m['by'] ?? '').toString(),
      t is int ? DateTime.fromMillisecondsSinceEpoch(t) : null,
      (m['message'] ?? '').toString(),
    );
  }
}

class AppUser {
  AppUser(this.uid, this.name, this.email, this.role);
  final String uid;
  final String name;
  final String email;
  final Role role;

  static AppUser fromJson(String uid, Object? v) {
    final m = v is Map ? v : const {};
    return AppUser(uid, (m['name'] ?? '').toString(), (m['email'] ?? '').toString(), roleFrom(m['role']));
  }
}
