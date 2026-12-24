import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

/// True where downloads can be saved to a file (phones, desktop – not a web browser).
const bool canSaveFiles = true;

/// Where downloads go: the app's own folder (Android: `Android/data/<app>/files/Download`), no permission needed.
Future<Directory> _downloadDir() async {
  Directory? base;
  if (Platform.isAndroid) base = await getExternalStorageDirectory();
  base ??= await getDownloadsDirectory();
  base ??= await getApplicationDocumentsDirectory();
  final dir = Directory('${base.path}${Platform.pathSeparator}Download');
  await dir.create(recursive: true);
  return dir;
}

/// Writes the download to a file (streamed, never all in memory) and returns its path.
Future<String> saveDownload(http.StreamedResponse r, String name, void Function(int got, int? total) onProgress) async {
  final dir = await _downloadDir();
  final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final file = File('${dir.path}${Platform.pathSeparator}$safe');
  final part = File('${file.path}.part');
  final sink = part.openWrite();
  var got = 0;
  try {
    await for (final chunk in r.stream) {
      sink.add(chunk);
      got += chunk.length;
      // The board's cache sends chunked responses, with the size in X-File-Size
      onProgress(got, r.contentLength ?? int.tryParse(r.headers['x-file-size'] ?? ''));
    }
    await sink.close();
    if (await file.exists()) await file.delete();
    await part.rename(file.path);
  } catch (_) {
    await sink.close().catchError((_) {});
    if (await part.exists()) await part.delete();
    rethrow;
  }
  return file.path;
}

/// Opens the file in another app ("Open with…").
Future<String?> openLocalFile(String path) async {
  final r = await OpenFilex.open(path);
  return r.type == ResultType.done ? null : r.message;
}
