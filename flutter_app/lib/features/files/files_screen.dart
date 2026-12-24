import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/cache_api.dart';
import '../../core/files_api.dart';
import '../../core/firebase_service.dart';
import '../kvm/kvm_client.dart';
import 'file_save.dart';
import 'network_drive_sheet.dart';

/// The user's files on the NAS, through the NAS agent: browse folders, download (and open), upload, new folder,
/// delete. A family member sees their own folder; the homeowner sees one folder per user.
///
/// The agent is looked for at the NAS's address on the home network first, then at the address in the settings
/// (Tailscale), with a short check ([firstReachableAgent]) instead of a long request that times out.
///
/// While the NAS is off (or can't be reached), the same screen shows the copy on the controller's microSD card
/// (CacheApi): the whole folder tree, read-only. Recently used files open right away; any other file offers to
/// turn the NAS on (only if it is off), and opens as soon as the agent answers.
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.firebase, required this.settings, this.kvm});
  final FirebaseService firebase;
  final AppSettings settings;

  /// For the board's address (null = the KVM address setting).
  final KvmClient? kvm;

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

  /// The agent addresses tried last (for messages).
  List<String> _tried = const [];

  /// Not null while showing the controller's copy instead of the NAS.
  CacheTree? _cache;
  CacheApi? _cacheApi;
  String _cacheUrl = '';

  /// A file (path as the user sees it) to open as soon as the agent answers (it wasn't in the cache).
  String? _pendingOpen;

  /// While showing the controller's copy and the NAS is expected (turning on, on, or a file waits for it): ask the
  /// agent every few seconds, and reload as soon as it answers. The controller says "on" when SSH answers, which is
  /// before the agent is up, so its state alone isn't enough.
  Timer? _waitTimer;
  DateTime _waitUntil = DateTime(2000);
  bool _probing = false;

  /// The board serves the cache on its video port, at the same address the KVM uses (it follows the IP the
  /// board reports in Firebase when the setting is the default `.local` name).
  CacheApi get cacheApi {
    final kvm = widget.kvm;
    final url = kvm == null ? widget.settings.cacheBaseUrl : 'http://${kvm.host}:${widget.settings.kvmVideoPort}';
    final key = '$url ${widget.settings.cacheToken}';
    if (_cacheApi == null || key != _cacheUrl) {
      _cacheApi?.close();
      _cacheApi = CacheApi(url, readToken: widget.settings.cacheToken);
      _cacheUrl = key;
    }
    return _cacheApi!;
  }

  bool get _fromCache => _cache != null;

  /// The board path of a path as this user sees it (null = a family member whose folder the board doesn't know).
  String? _boardPath(String viewPath) {
    if (widget.firebase.isHomeowner) return viewPath;
    final folder = _cache?.folderOf(widget.firebase.user?.uid);
    if (folder == null) return null;
    return viewPath.isEmpty ? folder : '$folder/$viewPath';
  }

  /// The agent found by the last successful load (actions are only offered then).
  FilesApi get api => _api ?? (throw const FilesApiException(503, 'The NAS is not reachable'));

  /// Finds the agent: the first address that answers its health check within 2 s. Null = none answered.
  Future<FilesApi?> _connect() async {
    final candidates = widget.settings.filesCandidates(_reportedIp);
    _tried = candidates;
    final url = await firstReachableAgent(candidates);
    if (url == null) return null;
    if (_api?.baseUrl != url) {
      _api?.close();
      _api = FilesApi(url, widget.firebase.idToken);
    }
    return _api;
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
        final wentDown = _nasOff(s.state) && !_nasOff(_nasState);
        _reportedIp = s.ip;
        if (mounted) setState(() => _nasState = s.state);
        if (ipChanged || cameUp || wentDown) {
          _load();
        } else if (_fromCache && (s.state == NasState.ready || s.state == NasState.waking)) {
          _waitForNas();
        }
      });
    }
    _load();
  }

  @override
  void dispose() {
    widget.settings.removeListener(_load);
    _statusSub?.cancel();
    _waitTimer?.cancel();
    _api?.close();
    _cacheApi?.close();
    super.dispose();
  }

  static bool _nasOff(NasState s) => s == NasState.off || s == NasState.noResponse || s == NasState.waking;

  /// [agentUp]: the agent just answered, so try it even if the controller still says "turning on".
  Future<void> _load({bool agentUp = false}) async {
    if (!widget.firebase.configured || !canSaveFiles) return;
    final path = _path;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // The NAS is known to be off: go straight to the controller's copy (the NAS would only time out)
      if (!agentUp && _nasOff(_nasState)) throw const FilesApiException(503, 'The NAS is off');
      final api = await _connect();
      if (api == null) throw FilesApiException(503, 'The NAS did not answer (${_tried.join(' / ')})');
      final entries = await api.list(path);
      if (!mounted || path != _path) return;
      _stopWaiting();
      setState(() {
        _entries = entries;
        _cache = null;
      });
      _openPending();
    } catch (e) {
      if (!mounted || path != _path) return;
      // The NAS can't be reached: show the controller's copy if it has one
      try {
        final tree = await cacheApi.load();
        if (!mounted || path != _path) return;
        _cache = tree;
        final dir = _boardPath(path);
        setState(() {
          _entries = dir != null && tree.hasFolder(dir) ? tree.list(dir) : const [];
          _error = null;
        });
        _waitForNas();
      } catch (_) {
        if (!mounted || path != _path) return;
        setState(() {
          _error = e;
          _entries = null;
          _cache = null;
        });
        _waitForNas();
      }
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
    final where = _api?.baseUrl ?? _tried.join(' / ');
    if (e is TimeoutException) return 'The NAS did not answer ($where)';
    return 'Can\'t reach the NAS at $where';
  }

  // ---------- waiting for the NAS ----------
  void _waitForNas() {
    final expected = _nasState == NasState.ready || _nasState == NasState.waking;
    if (!mounted || (_pendingOpen == null && !expected)) return;
    _waitUntil = DateTime.now().add(const Duration(minutes: 3));
    _waitTimer ??= Timer.periodic(const Duration(seconds: 3), (_) => _probe());
  }

  void _stopWaiting() {
    _waitTimer?.cancel();
    _waitTimer = null;
  }

  Future<void> _probe() async {
    if (_probing || _loading) return;
    if (DateTime.now().isAfter(_waitUntil)) {
      _stopWaiting();
      final p = _pendingOpen;
      _pendingOpen = null;
      if (p != null) _snack('The NAS did not answer, so ${p.split('/').last} was not opened. Try again later.');
      return;
    }
    _probing = true;
    try {
      final url = await firstReachableAgent(widget.settings.filesCandidates(_reportedIp));
      if (url != null && mounted) {
        _stopWaiting();
        _load(agentUp: true);
      }
    } finally {
      _probing = false;
    }
  }

  // ---------- actions ----------
  /// The agent answers and a file was waiting for it: open it (from whatever folder is shown now).
  void _openPending() {
    final p = _pendingOpen;
    if (p == null) return;
    _pendingOpen = null;
    _downloadPath(p, p.split('/').last);
  }

  /// A file that isn't on the controller. If the NAS is off: offer to turn it on. If it is on (or turning on), there
  /// is nothing to wake – the phone just can't reach it yet. Either way the file opens as soon as the agent answers.
  Future<void> _notOnController(String path, String name) async {
    if (_nasState == NasState.ready || _nasState == NasState.waking) {
      _pendingOpen = path;
      _snack(
        _nasState == NasState.waking
            ? 'The NAS is turning on – $name opens when it is up'
            : 'The NAS is on but not reachable from this phone yet – $name opens when it answers',
      );
      _waitForNas();
      return;
    }
    final ok = await _confirm(
      'Turn the NAS on?',
      '$name is not on the controller (only recently used files are). Turn the NAS on to open it? '
          'It takes about a minute; the file opens when the NAS is up.',
    );
    if (ok != true) return;
    try {
      await widget.firebase.wakeNas();
      _pendingOpen = path;
      _snack('Turning the NAS on…');
      _waitForNas();
    } catch (err) {
      _snack('Could not turn the NAS on: $err');
    }
  }

  Future<void> _download(NasEntry e) => _downloadPath(joinPath(_path, e.name), e.name);

  Future<void> _downloadPath(String path, String name) async {
    if (_transfer != null) return _snack('Wait for the current transfer to finish');
    String? boardPath;
    if (_fromCache) {
      boardPath = _boardPath(path);
      if (boardPath == null || !_cache!.isCached(boardPath)) return _notOnController(path, name);
    }
    setState(() {
      _transfer = '${_fromCache ? 'Opening from the controller' : 'Downloading'} $name';
      _progress = 0;
    });
    try {
      final r = boardPath != null ? await cacheApi.download(boardPath) : await api.download(path);
      final local = await saveDownload(r, name, (got, total) {
        if (mounted) setState(() => _progress = total == null || total == 0 ? null : got / total);
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved $name'),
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
            IconButton(
              tooltip: 'Connect from a computer (Samba)',
              icon: const Icon(Icons.lan_outlined),
              onPressed: () => showNetworkDriveSheet(context, widget.settings, _reportedIp),
            ),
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
        floatingActionButton: _entries == null || _atUsersTop || _fromCache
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
    if (_fromCache && _boardPath('') == null) {
      return _message(
        Icons.power_off,
        'The NAS is off',
        'The controller doesn\'t have your folder yet: open Files once while the NAS is on. '
            'Or turn the NAS on in the Power tab.',
      );
    }
    final entries = _entries;
    if (entries == null) return const Center(child: CircularProgressIndicator());
    if (entries.isEmpty && !_fromCache) {
      return _message(
        Icons.folder_open,
        'Empty folder',
        _atUsersTop ? 'No user folders yet.' : 'Tap + to upload a file or make a folder.',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 88),
      children: [
        if (_fromCache) _cacheBanner(),
        if (_fromCache && entries.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Empty folder', textAlign: TextAlign.center),
          ),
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
            trailing: _atUsersTop || (_fromCache && e.isDir)
                ? const Icon(Icons.chevron_right)
                : _fromCache
                ? _cachedIcon(e)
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

  bool _isCached(NasEntry e) {
    final p = _boardPath(joinPath(_path, e.name));
    return p != null && (_cache?.isCached(p) ?? false);
  }

  Widget _cachedIcon(NasEntry e) => _isCached(e)
      ? Tooltip(
          message: 'On the controller: opens right away',
          child: Icon(Icons.offline_bolt, color: Theme.of(context).colorScheme.primary),
        )
      : Tooltip(
          message: _nasState == NasState.ready || _nasState == NasState.waking
              ? 'Only on the NAS: opens when the NAS can be reached'
              : 'Only on the NAS: opening it turns the NAS on',
          child: Icon(Icons.power_settings_new, color: Theme.of(context).colorScheme.outline),
        );

  /// What the controller says about the NAS – not just "off": the copy is also shown when the NAS is on but this
  /// phone can't reach it (another network without Tailscale, a wrong address).
  Widget _cacheBanner() {
    final g = _cache?.generated;
    final copy = 'This is the copy on the controller${g == null ? '' : ' (as of ${_date(g)})'}, read-only.';
    final (IconData icon, String title, String body) = switch (_nasState) {
      NasState.waking => (Icons.hourglass_top, 'The NAS is turning on', '$copy The files appear as soon as it is up.'),
      NasState.ready => (
        Icons.wifi_off,
        'The NAS is on, but this phone can\'t reach it',
        '$copy Away from home, turn Tailscale on. Tried: ${_tried.isEmpty ? '-' : _tried.join(', ')}. '
            'Files marked ⚡ open right away; the others open when the NAS answers.',
      ),
      NasState.off || NasState.noResponse => (
        Icons.power_off,
        'The NAS is off',
        '$copy Files marked ⚡ open right away; the others turn the NAS on.',
      ),
      _ => (Icons.help_outline, 'The NAS can\'t be reached', '$copy Files marked ⚡ open right away.'),
    };
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: ListTile(leading: Icon(icon), title: Text(title), subtitle: Text(body)),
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
