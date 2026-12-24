import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'files_api.dart';

/// Client for the file cache on the controller's microSD card (ESP32/nas_controller/nas_cache.h, port 81).
///
/// While the NAS is off, the Files tab shows the folder tree the NAS agent last sent to the board, and opens the
/// files the board has a copy of. Read-only: the cache is never the only copy of a file.
///
/// Paths on the board are relative to the NAS's users folder (`bob/photos/a.jpg`) – what the homeowner sees.
/// A family member sees their own folder as the top, so their paths get their folder name in front ([CacheTree.folderOf]).
class CacheApi {
  CacheApi(this.baseUrl, {this.readToken = '', http.Client? client}) : _client = client ?? http.Client();

  /// e.g. `http://nas-kvm.local:81` (the board's video port).
  final String baseUrl;

  /// CACHE_READ_TOKEN from the board's SECRETS.h, if it has one.
  final String readToken;
  final http.Client _client;

  static const timeout = Duration(seconds: 6);

  Uri uri(String endpoint, [Map<String, String>? query]) {
    final base = Uri.parse(baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl);
    final q = {...?query, if (readToken.isNotEmpty) 'auth': readToken};
    return base.replace(path: '${base.path}/cache/$endpoint', queryParameters: q.isEmpty ? null : q);
  }

  /// The folder tree and which files are cached. Throws if the board is unreachable or has no tree yet.
  Future<CacheTree> load() async {
    final tree = await _getJson('tree');
    final list = await _getJson('list');
    return CacheTree.fromJson(tree as Map, list as List);
  }

  /// A cached file as a byte stream. Throws [FilesApiException] 404 if the board has no copy.
  Future<http.StreamedResponse> download(String boardPath) async {
    final r = await _client.send(http.Request('GET', uri('file', {'path': boardPath}))).timeout(timeout);
    if (r.statusCode != 200) {
      throw FilesApiException.fromResponse(r.statusCode, await r.stream.bytesToString());
    }
    return r;
  }

  Future<Object?> _getJson(String endpoint) async {
    final r = await _client.get(uri(endpoint)).timeout(timeout);
    final body = utf8.decode(r.bodyBytes);
    if (r.statusCode != 200) throw FilesApiException.fromResponse(r.statusCode, body);
    return jsonDecode(body);
  }

  void close() => _client.close();
}

/// The board's copy of the NAS folder tree, plus which files it has a copy of.
class CacheTree {
  CacheTree(this.generated, this.folders, this.entries, this.cached);

  /// When the NAS agent made the tree (the NAS's clock).
  final DateTime? generated;

  /// uid -> folder name under users/.
  final Map<String, String> folders;

  /// Every folder and file, keyed by board path.
  final Map<String, CacheTreeEntry> entries;

  /// Board path -> (size, mtime) of the cached copies.
  final Map<String, (int, int)> cached;

  factory CacheTree.fromJson(Map tree, List list) {
    final g = (tree['generated'] as num?)?.toInt();
    final entries = <String, CacheTreeEntry>{};
    for (final e in (tree['entries'] as List? ?? const [])) {
      final m = e as Map;
      final p = m['path'].toString();
      entries[p] = CacheTreeEntry(p, m['dir'] == true, (m['size'] as num?)?.toInt() ?? 0, (m['mtime'] as num?)?.toInt() ?? 0);
    }
    return CacheTree(
      g == null ? null : DateTime.fromMillisecondsSinceEpoch(g * 1000),
      {for (final kv in ((tree['folders'] as Map?) ?? const {}).entries) kv.key.toString(): kv.value.toString()},
      entries,
      {
        for (final e in list)
          (e as Map)['path'].toString(): ((e['size'] as num?)?.toInt() ?? 0, (e['mtime'] as num?)?.toInt() ?? 0),
      },
    );
  }

  /// The folder of [uid], or null if the tree doesn't know it (the user never used Files while the NAS was on).
  String? folderOf(String? uid) => uid == null ? null : folders[uid];

  /// True if the board's copy of [boardPath] is the same as the file in the tree.
  bool isCached(String boardPath) {
    final e = entries[boardPath];
    final c = cached[boardPath];
    return e != null && c != null && c.$1 == e.size && c.$2 == e.mtime;
  }

  /// What's directly inside [dir] (board path, "" = users/), folders first, like the agent's listing.
  List<NasEntry> list(String dir) {
    final prefix = dir.isEmpty ? '' : '$dir/';
    final out = <NasEntry>[];
    for (final e in entries.values) {
      if (!e.path.startsWith(prefix)) continue;
      final rest = e.path.substring(prefix.length);
      if (rest.isEmpty || rest.contains('/')) continue;
      out.add(NasEntry(rest, e.isDir, e.size, DateTime.fromMillisecondsSinceEpoch(e.mtime * 1000)));
    }
    out.sort((a, b) => a.isDir != b.isDir ? (a.isDir ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  bool hasFolder(String dir) => dir.isEmpty || (entries[dir]?.isDir ?? false);
}

class CacheTreeEntry {
  const CacheTreeEntry(this.path, this.isDir, this.size, this.mtime);
  final String path;
  final bool isDir;
  final int size;
  final int mtime;
}
