import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/files_api.dart';
import '../../core/firebase_service.dart';
import 'file_save.dart';

/// The user's files on the NAS, through the NAS agent: browse folders, download (and open), upload, new folder,
/// delete. A family member sees their own folder; the homeowner sees one folder per user.
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.firebase, required this.settings});
  final FirebaseService firebase;
  final AppSettings settings;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  String _path = '';
  List<NasEntry>? _entries;
  Object? _error;
  bool _loading = false;
  String _reportedIp = '';
  StreamSubscription<NasStatus>? _statusSub;
  NasState _nasState = NasState.unknown;

  /// The running transfer (one at a time): label and progress 0..1 (null = unknown).
  String? _transfer;
  double? _progress;

  FilesApi? _api;
  String _apiUrl = '';

  FilesApi get api {
    final url = widget.settings.filesBaseUrl(_reportedIp);
    if (_api == null || url != _apiUrl) {
      _api?.close();
      _api = FilesApi(url, widget.firebase.idToken);
      _apiUrl = url;
    }
    return _api!;
  }

  bool get _atUsersTop => widget.firebase.isHomeowner && _path.isEmpty;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_load);
    if (widget.firebase.configured) {
      _statusSub = widget.firebase.nasStatus().listen((s) {
        final ipChanged = s.ip != _reportedIp;
        final cameUp = s.state == NasState.ready && _nasState != NasState.ready;
        _reportedIp = s.ip;
        if (mounted) setState(() => _nasState = s.state);
        if (ipChanged || cameUp) _load();
      });
    }
    _load();
  }

  @override
  void dispose() {
    widget.settings.removeListener(_load);
    _statusSub?.cancel();
    _api?.close();
    super.dispose();
  }

  Future<void> _load() async {
    if (!widget.firebase.configured || !canSaveFiles) return;
    final path = _path;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await api.list(path);
      if (!mounted || path != _path) return;
      setState(() => _entries = entries);
    } catch (e) {
      if (!mounted || path != _path) return;
      setState(() {
        _error = e;
        _entries = null;
      });
    } finally {
      if (mounted && path == _path) setState(() => _loading = false);
    }
  }

  void _open(String path) {
    setState(() {
      _path = path;
      _entries = null;
    });
    _load();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _describe(Object e) {
    if (e is FilesApiException) return e.message;
    if (e is TimeoutException) return 'The NAS did not answer (${api.baseUrl})';
    return 'Can\'t reach the NAS at ${api.baseUrl}';
  }

  // ---------- actions ----------
  Future<void> _download(NasEntry e) async {
    if (_transfer != null) return _snack('Wait for the current transfer to finish');
    final path = joinPath(_path, e.name);
    setState(() {
      _transfer = 'Downloading ${e.name}';
      _progress = 0;
    });
    try {
      final r = await api.download(path);
      final local = await saveDownload(r, e.name, (got, total) {
        if (mounted) setState(() => _progress = total == null || total == 0 ? null : got / total);
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved ${e.name}'),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () async {
              final err = await openLocalFile(local);
              if (err != null) _snack('Can\'t open: $err');
            },
          ),
        ),
      );
      final err = await openLocalFile(local);
      if (err != null) _snack('Saved to $local');
    } catch (err) {
      _snack('Download failed: ${_describe(err)}');
    } finally {
      if (mounted) setState(() => _transfer = null);
    }
  }

  Future<void> _upload() async {
    if (_transfer != null) return _snack('Wait for the current transfer to finish');
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final dir = _path;
    for (final f in picked) {
      final length = f.lengthSync() ?? await f.length();
      if (length == null) {
        _snack('Can\'t read ${f.name}');
        continue;
      }
      var overwrite = false;
      if (_entries?.any((e) => e.name == f.name) ?? false) {
        overwrite = await _confirm('Replace ${f.name}?', 'A file with this name is already in the folder.') ?? false;
        if (!overwrite) continue;
      }
      setState(() {
        _transfer = 'Uploading ${f.name}';
        _progress = 0;
      });
      try {
        await api.upload(
          joinPath(dir, f.name),
          f.readAsByteStream(),
          length,
          overwrite: overwrite,
          onProgress: (sent) {
            if (mounted) setState(() => _progress = length == 0 ? null : sent / length);
          },
        );
        _snack('Uploaded ${f.name}');
      } catch (e) {
        _snack('Upload of ${f.name} failed: ${_describe(e)}');
      } finally {
        if (mounted) setState(() => _transfer = null);
      }
    }
    _load();
  }

  Future<void> _newFolder() async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, c.text), child: const Text('Create')),
        ],
      ),
    );
    final n = name?.trim() ?? '';
    if (n.isEmpty) return;
    if (n.contains('/') || n.contains('\\') || n == '.' || n == '..') return _snack('Invalid folder name');
    try {
      await api.mkdir(joinPath(_path, n));
      _load();
    } catch (e) {
      _snack('Could not create the folder: ${_describe(e)}');
    }
  }

  Future<void> _delete(NasEntry e) async {
    final ok = await _confirm(
      'Delete ${e.name}?',
      e.isDir ? 'Only an empty folder can be deleted.' : 'The file is deleted from the NAS.',
    );
    if (ok != true) return;
    try {
      await api.delete(joinPath(_path, e.name));
      _load();
    } catch (err) {
      _snack('Could not delete: ${_describe(err)}');
    }
  }

  Future<bool?> _confirm(String title, String body) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('OK')),
      ],
    ),
  );

  // ---------- UI ----------
  @override
  Widget build(BuildContext context) {
    final canGoUp = _path.isNotEmpty;
    return PopScope(
      canPop: !canGoUp,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && canGoUp) _open(parentPath(_path));
      },
      child: Scaffold(
        appBar: AppBar(
          leading: canGoUp
              ? IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => _open(parentPath(_path)))
              : null,
          title: Text(_path.isEmpty ? 'Files' : _path.split('/').last),
          actions: [
            IconButton(tooltip: 'Refresh', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
          ],
          bottom: _transfer == null
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(36),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$_transfer${_progress == null ? '' : '  ${(_progress! * 100).round()}%'}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(value: _progress),
                      ],
                    ),
                  ),
                ),
        ),
        floatingActionButton: _entries == null || _atUsersTop
            ? null
            : FloatingActionButton(
                tooltip: 'Upload or new folder',
                onPressed: _transfer != null ? null : _addMenu,
                child: const Icon(Icons.add),
              ),
        body: RefreshIndicator(onRefresh: _load, child: _body()),
      ),
    );
  }

  void _addMenu() => showModalBottomSheet<void>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.upload_file),
            title: const Text('Upload a file'),
            onTap: () {
              Navigator.pop(context);
              _upload();
            },
          ),
          ListTile(
            leading: const Icon(Icons.create_new_folder_outlined),
            title: const Text('New folder'),
            onTap: () {
              Navigator.pop(context);
              _newFolder();
            },
          ),
        ],
      ),
    ),
  );

  Widget _message(IconData icon, String title, String body, {Widget? action}) => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const SizedBox(height: 48),
      Icon(icon, size: 56, color: Theme.of(context).colorScheme.outline),
      const SizedBox(height: 16),
      Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      Text(body, textAlign: TextAlign.center),
      if (action != null) ...[const SizedBox(height: 16), Center(child: action)],
    ],
  );

  Widget _body() {
    if (!widget.firebase.configured) {
      return _message(Icons.cloud_off, 'Needs Firebase', 'Files on the NAS need a signed-in account.');
    }
    if (!canSaveFiles) {
      return _message(Icons.phone_android, 'Use the phone app', 'Files on the NAS work in the Android app.');
    }
    if (_error != null) {
      final off = _nasState == NasState.off || _nasState == NasState.noResponse;
      return _message(
        off ? Icons.power_off : Icons.cloud_off,
        off ? 'The NAS is off' : 'Can\'t open the files',
        off
            ? 'Turn it on in the Power tab, then come back here.'
            : '${_describe(_error!)}\n\nIs the NAS on, and is this phone on the home network (or is the files '
                  'address in Settings set)?',
        action: OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Try again')),
      );
    }
    final entries = _entries;
    if (entries == null) return const Center(child: CircularProgressIndicator());
    if (entries.isEmpty) {
      return _message(
        Icons.folder_open,
        'Empty folder',
        _atUsersTop ? 'No user folders yet.' : 'Tap + to upload a file or make a folder.',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 88),
      children: [
        if (_atUsersTop)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('One folder per user. Open one to see or add files.'),
          ),
        for (final e in entries)
          ListTile(
            leading: Icon(e.isDir ? (_atUsersTop ? Icons.person_outline : Icons.folder) : _iconFor(e.name)),
            title: Text(e.name),
            subtitle: Text(e.isDir ? _date(e.modified) : '${formatSize(e.size)} · ${_date(e.modified)}'),
            onTap: () => e.isDir ? _open(joinPath(_path, e.name)) : _download(e),
            trailing: _atUsersTop
                ? const Icon(Icons.chevron_right)
                : PopupMenuButton<String>(
                    onSelected: (v) => v == 'delete' ? _delete(e) : _download(e),
                    itemBuilder: (context) => [
                      if (!e.isDir) const PopupMenuItem(value: 'download', child: Text('Download and open')),
                      const PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
          ),
      ],
    );
  }

  static String _date(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  static IconData _iconFor(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    return switch (ext) {
      'jpg' || 'jpeg' || 'png' || 'gif' || 'heic' || 'webp' || 'bmp' => Icons.image_outlined,
      'mp4' || 'mov' || 'mkv' || 'avi' || 'webm' => Icons.movie_outlined,
      'mp3' || 'wav' || 'm4a' || 'flac' || 'ogg' => Icons.audiotrack_outlined,
      'pdf' => Icons.picture_as_pdf_outlined,
      'zip' || 'rar' || '7z' || 'tar' || 'gz' => Icons.archive_outlined,
      'txt' || 'md' || 'doc' || 'docx' || 'odt' => Icons.description_outlined,
      _ => Icons.insert_drive_file_outlined,
    };
  }
}
