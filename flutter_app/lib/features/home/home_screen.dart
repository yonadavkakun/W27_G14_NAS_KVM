import 'package:material_ui/material_ui.dart';

import '../../core/firebase_service.dart';
import '../../app.dart' show AppTab;
import '../power/nas_state_view.dart';

/// Start page: the NAS state and one tile per part of the project.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.firebase,
    required this.onOpen,
    required this.onSettings,
    this.kvmAllowed = true,
  });
  final FirebaseService firebase;
  final void Function(AppTab tab) onOpen;
  final bool kvmAllowed;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final fb = firebase;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Home NAS'),
        actions: [IconButton(tooltip: 'Settings', onPressed: onSettings, icon: const Icon(Icons.settings))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (fb.configured && fb.user != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('Hi ${fb.userName.isEmpty ? '' : fb.userName}', style: text.titleLarge),
            ),
          if (fb.configured)
            StreamBuilder<NasStatus>(
              stream: fb.nasStatus(),
              builder: (context, snap) => NasStateCard(status: snap.data, error: snap.error),
            )
          else
            const Card(
              child: ListTile(
                leading: Icon(Icons.cloud_off),
                title: Text('Local mode'),
                subtitle: Text('Firebase is not connected yet. The KVM and Wake-on-LAN from this phone work.'),
              ),
            ),
          const SizedBox(height: 12),
          if (kvmAllowed)
            _Tile(
              icon: Icons.desktop_windows_outlined,
              title: 'KVM – control the computer',
              subtitle: 'See its screen, click, type – also in the BIOS',
              onTap: () => onOpen(AppTab.kvm),
            ),
          _Tile(
            icon: Icons.power_settings_new,
            title: 'Power',
            subtitle: 'Turn the NAS on (Wake-on-LAN) and off',
            onTap: () => onOpen(AppTab.power),
          ),
          _Tile(
            icon: Icons.folder_outlined,
            title: 'Files',
            subtitle: 'Your folder on the NAS: download, upload, delete',
            onTap: () => onOpen(AppTab.files),
          ),
          _Tile(
            icon: Icons.folder_shared_outlined,
            title: 'NAS – network drive',
            subtitle: 'Shared folder address, status, cached files',
            onTap: () => onOpen(AppTab.nas),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      leading: Icon(icon, size: 32),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    ),
  );
}
