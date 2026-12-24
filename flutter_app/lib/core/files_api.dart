import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Client for the file API of the NAS agent (NAS/agent/nas_agent.py, port 8095).
///
/// Every request carries the user's Firebase ID token; the agent checks it with Firebase and gives the user
/// their own folder (the homeowner sees everyone's folders). Paths are relative to what the user sees.
class FilesApi {
  FilesApi(this.baseUrl, this.token, {http.Client? client}) : _client = client ?? http.Client();

  /// e.g. `http://192.168.1.100:8095`, or the Funnel address `https://<nas>.<tailnet>.ts.net`.
  final String baseUrl;

  /// Returns a fresh Firebase ID token (Firebase refreshes it when it's about to expire).
  final Future<String?> Function() token;
  final http.Client _client;

  static const timeout = Duration(seconds: 15);

  Uri uri(String endpoint, [Map<String, String>? query]) {
    final base = Uri.parse(baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl);
    return base.replace(path: '${base.path}/api/$endpoint', queryParameters: query);
  }

  Future<Map<String, String>> headers() async {
    final t = await token();
    if (t == null || t.isEmpty) throw const FilesApiException(401, 'Not signed in');
    return {'Authorization': 'Bearer $t'};
  }

  Future<bool> health() async {
    try {
      final r = await _client.get(uri('health')).timeout(const Duration(seconds: 4));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<List<NasEntry>> list(String path) async {
    final r = await _send(() async => _client.get(uri('files', {'path': path}), headers: await headers()));
    final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
    return [for (final e in (body['entries'] as List? ?? const [])) NasEntry.fromJson(e as Map)];
  }

  Future<void> mkdir(String path) =>
      _send(() async => _client.post(uri('mkdir', {'path': path}), headers: await headers()));

  Future<void> delete(String path) =>
      _send(() async => _client.delete(uri('files', {'path': path}), headers: await headers()));

  // ---------- safe shutdown ----------
  /// What keeps the NAS busy right now, and a scheduled shutdown if there is one.
  Future<NasActivity> activity() async {
    final r = await _send(() async => _client.get(uri('activity'), headers: await headers()));
    return NasActivity.fromJson(jsonDecode(utf8.decode(r.bodyBytes)) as Map);
  }

  /// Ask the agent to shut the NAS down (after its delay, 60 s). Throws [NasBusyException] if someone is using it
  /// (unless [force]; only the homeowner may force).
  Future<NasActivity> shutdown({bool force = false}) async {
    final r = await _client
        .post(uri('shutdown', force ? {'force': '1'} : null), headers: await headers())
        .timeout(timeout);
    final body = utf8.decode(r.bodyBytes);
    if (r.statusCode == 409) {
      final j = jsonDecode(body) as Map;
      throw NasBusyException([for (final x in (j['reasons'] as List? ?? const [])) x.toString()]);
    }
    if (r.statusCode >= 300) throw FilesApiException.fromResponse(r.statusCode, body);
    return activity();
  }

  Future<void> cancelShutdown() => _send(() async => _client.post(uri('shutdown/cancel'), headers: await headers()));

  /// Download as a byte stream.
  Future<http.StreamedResponse> download(String path) async {
    final req = http.Request('GET', uri('download', {'path': path}))..headers.addAll(await headers());
    final r = await _client.send(req).timeout(timeout);
    if (r.statusCode != 200) {
      final body = await r.stream.bytesToString();
      throw FilesApiException.fromResponse(r.statusCode, body);
    }
    return r;
  }

  /// Uploads [length] bytes from [data] to [path]. [onProgress] gets the bytes sent so far.
  Future<void> upload(
    String path,
    Stream<List<int>> data,
    int length, {
    bool overwrite = false,
    void Function(int sent)? onProgress,
  }) async {
    final req = http.StreamedRequest('PUT', uri('upload', {'path': path, if (overwrite) 'overwrite': '1'}))
      ..headers.addAll(await headers())
      ..headers['Content-Type'] = 'application/octet-stream'
      ..contentLength = length;
    var sent = 0;
    final pump = data
        .map((chunk) {
          sent += chunk.length;
          onProgress?.call(sent);
          return chunk;
        })
        .pipe(req.sink as StreamConsumer<List<int>>)
        .catchError((Object _) {});
    final r = await _client.send(req);
    await pump;
    final body = await r.stream.bytesToString();
    if (r.statusCode != 201) throw FilesApiException.fromResponse(r.statusCode, body);
  }

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    final r = await request().timeout(timeout);
    if (r.statusCode >= 300) throw FilesApiException.fromResponse(r.statusCode, utf8.decode(r.bodyBytes));
    return r;
  }

  void close() => _client.close();
}

/// The first of [candidates] (agent base URLs, best first) whose /api/health answers within [timeout], or null.
/// All are asked at once, so this takes at most [timeout] – instead of waiting for a long request to an address
/// that can't be reached (e.g. the Tailscale address while Tailscale is off).
Future<String?> firstReachableAgent(
  List<String> candidates, {
  Duration timeout = const Duration(seconds: 2),
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  try {
    final answers = [
      for (final url in candidates)
        c
            .get(FilesApi(url, () async => null, client: c).uri('health'))
            .timeout(timeout)
            .then((r) => r.statusCode == 200, onError: (Object _) => false),
    ];
    for (var i = 0; i < candidates.length; i++) {
      if (await answers[i]) return candidates[i];
    }
    return null;
  } finally {
    if (client == null) c.close();
  }
}

class NasEntry {
  const NasEntry(this.name, this.isDir, this.size, this.modified);
  final String name;
  final bool isDir;
  final int size;
  final DateTime modified;

  factory NasEntry.fromJson(Map m) => NasEntry(
    m['name'].toString(),
    m['dir'] == true,
    (m['size'] as num?)?.toInt() ?? 0,
    DateTime.fromMillisecondsSinceEpoch(((m['mtime'] as num?)?.toInt() ?? 0) * 1000),
  );
}

/// GET /api/activity
class NasActivity {
  const NasActivity(this.reasons, this.shutdownInS, this.shutdownBy, this.lastError);
  final List<String> reasons;

  /// Seconds until the scheduled shutdown, or null if none is scheduled.
  final int? shutdownInS;
  final String shutdownBy;
  final String lastError;

  bool get busy => reasons.isNotEmpty;

  factory NasActivity.fromJson(Map m) {
    final sd = m['shutdown'];
    return NasActivity(
      [for (final x in (m['reasons'] as List? ?? const [])) x.toString()],
      sd is Map ? (sd['in_s'] as num?)?.toInt() : null,
      sd is Map ? (sd['by'] ?? '').toString() : '',
      (m['last_error'] ?? '').toString(),
    );
  }
}

class NasBusyException implements Exception {
  const NasBusyException(this.reasons);
  final List<String> reasons;

  @override
  String toString() => 'The NAS is in use: ${reasons.join('; ')}';
}

class FilesApiException implements Exception {
  const FilesApiException(this.status, this.message);
  final int status;
  final String message;

  factory FilesApiException.fromResponse(int status, String body) {
    var msg = body;
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] != null) msg = j['error'].toString();
    } catch (_) {}
    return FilesApiException(status, msg.isEmpty ? 'HTTP $status' : msg);
  }

  @override
  String toString() => message;
}

/// "1.2 MB"
String formatSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i == 0 ? '$bytes B' : '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

/// Joins a folder path and a name ("" + "a" = "a", "a" + "b" = "a/b").
String joinPath(String dir, String name) => dir.isEmpty ? name : '$dir/$name';

/// The parent folder ("a/b" -> "a", "a" -> "").
String parentPath(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? '' : path.substring(0, i);
}
