import 'package:material_ui/material_ui.dart';

import '../../core/firebase_service.dart';

String formatTime(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  final now = DateTime.now();
  final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
  final time = '${two(t.hour)}:${two(t.minute)}';
  return sameDay ? time : '${t.day}/${t.month} $time';
}

({IconData icon, Color color, String label}) nasStateLook(NasState s) => switch (s) {
  NasState.off => (icon: Icons.bedtime, color: Colors.blueGrey, label: 'Off (saving power)'),
  NasState.waking => (icon: Icons.hourglass_top, color: Colors.amber, label: 'Turning on…'),
  NasState.ready => (icon: Icons.check_circle, color: Colors.green, label: 'On – ready'),
  NasState.shuttingDown => (icon: Icons.power_settings_new, color: Colors.orange, label: 'Shutting down…'),
  NasState.noResponse => (icon: Icons.error_outline, color: Colors.red, label: 'No response after waking'),
  NasState.error => (icon: Icons.error, color: Colors.red, label: 'Problem'),
  NasState.unknown => (icon: Icons.help_outline, color: Colors.grey, label: 'Unknown – no report from the controller'),
};

class NasStateCard extends StatelessWidget {
  const NasStateCard({super.key, required this.status, this.error});
  final NasStatus? status;
  final Object? error;

  @override
  Widget build(BuildContext context) {
    final st = status;
    final look = nasStateLook(st?.state ?? NasState.unknown);
    final details = [
      if (error != null) 'Could not read the state: $error',
      if (st?.controllerOffline ?? false) '⚠ The controller has not reported for a while – it may be offline',
      if (st != null && st.message.isNotEmpty) st.message,
      if (st?.updatedAt != null) 'Updated ${formatTime(st!.updatedAt!)}',
    ].join('\n');
    return Card(
      child: ListTile(
        leading: Icon(look.icon, color: look.color, size: 36),
        title: Text('NAS: ${look.label}'),
        subtitle: details.isEmpty ? null : Text(details),
      ),
    );
  }
}
