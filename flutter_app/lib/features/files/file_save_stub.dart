import 'package:http/http.dart' as http;

/// A web browser can't reach the NAS over plain http from the https site, and can't save files this way.
const bool canSaveFiles = false;

Future<String> saveDownload(http.StreamedResponse r, String name, void Function(int got, int? total) onProgress) =>
    Future.error(UnsupportedError('Downloads need the phone app.'));

Future<String?> openLocalFile(String path) async => 'Not supported in a browser';
