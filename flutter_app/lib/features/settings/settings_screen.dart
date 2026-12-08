import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/firebase_service.dart';
import '../../core/net/wol.dart';
import '../kvm/kvm_client.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.settings, required this.firebase, required this.kvm});
  final AppSettings settings;
  final FirebaseService firebase;
  final KvmClient kvm;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final AppSettings s = widget.settings;
  late final _kvmHost = TextEditingController(text: s.kvmHost);
  late final _kvmPort = TextEditingController(text: '${s.kvmPort}');
  late final _kvmVideoPort = TextEditingController(text: '${s.kvmVideoPort}');
  late final _kvmToken = TextEditingController(text: s.kvmToken);
  late final _nasIp = TextEditingController(text: s.nasIp);
  late final _nasMac = TextEditingController(text: s.nasMac);
  late final _broadcast = TextEditingController(text: s.broadcastAddress);
  late final _share = TextEditingController(text: s.shareName);
  late final _filesUrl = TextEditingController(text: s.filesUrl);

  Future<void> _save() async {
    final mac = _nasMac.text.trim();
    if (mac.isNotEmpty && parseMac(mac) == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('MAC address should look like AA:BB:CC:DD:EE:FF')));
      return;
    }
    await s.update((s) {
      s.kvmHost = _kvmHost.text.trim();
      s.kvmPort = int.tryParse(_kvmPort.text) ?? 80;
      s.kvmVideoPort = int.tryParse(_kvmVideoPort.text) ?? 81;
      s.kvmToken = _kvmToken.text.trim();
      s.nasIp = _nasIp.text.trim();
      s.nasMac = mac.toUpperCase();
      s.broadcastAddress = _broadcast.text.trim();
      s.shareName = _share.text.trim();
      s.filesUrl = _filesUrl.text.trim();
    });
    widget.kvm.reconnect();
    var msg = 'Saved';
    final fb = widget.firebase;
    if (fb.configured && fb.isHomeowner && s.kvmToken.isNotEmpty) {
      // Share the KVM token with the homeowner's other devices (family members can't read it)
      try {
        await fb.setKvmToken(s.kvmToken);
      } catch (e) {
        msg = 'Saved on this phone; could not save the KVM token to Firebase ($e)';
      }
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final fb = widget.firebase;
    final text = Theme.of(context).textTheme;
    Widget field(TextEditingController c, String label, {String? hint, TextInputType? type, bool secret = false}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            controller: c,
            keyboardType: type,
            obscureText: secret,
            autocorrect: false,
            decoration: InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder()),
          ),
        );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Account', style: text.titleMedium),
          if (!fb.configured)
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.cloud_off),
              title: Text('Firebase not connected'),
              subtitle: Text('Run "flutterfire configure" (see flutter_app/README.md).'),
            )
          else if (fb.user != null) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.person),
              title: Text(fb.userName.isEmpty ? (fb.user!.email ?? '') : fb.userName),
              subtitle: Text('${fb.user!.email ?? ''} · ${fb.role.name}'),
              trailing: TextButton(onPressed: fb.signOut, child: const Text('Sign out')),
            ),
            if (fb.isHomeowner)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.group),
                title: const Text('Family members'),
                subtitle: const Text('Approve or block accounts'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => UsersScreen(firebase: fb))),
              ),
          ],
          const Divider(height: 32),
          Text('KVM board (ESP32-S3 CAM)', style: text.titleMedium),
          const SizedBox(height: 8),
          field(_kvmHost, 'Address', hint: '192.168.1.50 or nas-kvm.local', type: TextInputType.url),
          Text(
            'From outside the home (Tailscale) use the IP address – "nas-kvm.local" only works on the home network. '
            'Reserve a fixed IP for the board in the router.',
            style: text.bodySmall,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: field(_kvmPort, 'Control port', type: TextInputType.number)),
              const SizedBox(width: 12),
              Expanded(child: field(_kvmVideoPort, 'Video port', type: TextInputType.number)),
            ],
          ),
          field(_kvmToken, 'Access token', hint: 'KVM_TOKEN from SECRETS.h', secret: true),
          Text(
            'The homeowner enters it once; it is saved in Firebase (homeowner only) and loaded on the homeowner\'s '
            'other devices. Family members have no KVM.',
            style: text.bodySmall,
          ),
          const SizedBox(height: 12),
          const Divider(height: 32),
          Text('NAS', style: text.titleMedium),
          const SizedBox(height: 8),
          field(_nasIp, 'NAS IP address', type: TextInputType.url),
          field(_nasMac, 'NAS MAC address (for Wake-on-LAN)', hint: 'AA:BB:CC:DD:EE:FF'),
          field(_broadcast, 'Broadcast address', hint: '255.255.255.255 or 192.168.1.255', type: TextInputType.url),
          field(_share, 'Shared folder name'),
          field(
            _filesUrl,
            'Files address (optional)',
            hint: 'empty = http://<NAS IP>:${AppSettings.agentPort}',
            type: TextInputType.url,
          ),
          Text(
            'Leave empty at home: the app uses the NAS address the controller reports. From outside the home, '
            'the NAS\'s Funnel address (https://….ts.net).',
            style: text.bodySmall,
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
    );
  }
}

class UsersScreen extends StatelessWidget {
  const UsersScreen({super.key, required this.firebase});
  final FirebaseService firebase;

  @override
  Widget build(BuildContext context) {
    final me = firebase.user?.uid;
    return Scaffold(
      appBar: AppBar(title: const Text('Family members')),
      body: StreamBuilder<List<AppUser>>(
        stream: firebase.users(),
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}'));
          final users = snap.data;
          if (users == null) return const Center(child: CircularProgressIndicator());
          users.sort((a, b) => a.role.index.compareTo(b.role.index));
          return ListView(
            children: [
              for (final u in users)
                ListTile(
                  leading: Icon(u.role == Role.pending ? Icons.hourglass_empty : Icons.person),
                  title: Text(u.name.isEmpty ? u.email : u.name),
                  subtitle: Text(u.email),
                  trailing: u.uid == me
                      ? Text(u.role.name)
                      : DropdownButton<Role>(
                          value: u.role == Role.unknown ? Role.pending : u.role,
                          items: [
                            for (final r in const [
                              Role.homeowner,
                              Role.family,
                              Role.pending,
                              Role.blocked,
                              Role.device,
                            ])
                              DropdownMenuItem(value: r, child: Text(r.name)),
                          ],
                          onChanged: (r) => r == null ? null : firebase.setRole(u.uid, r),
                        ),
                ),
            ],
          );
        },
      ),
    );
  }
}
