import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/app_settings.dart';
import 'package:home_nas/core/files_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('list sends the token and parses entries', () async {
    late http.Request seen;
    final api = FilesApi(
      'http://10.0.0.5:8095',
      () async => 'TOKEN',
      client: MockClient((r) async {
        seen = r;
        return http.Response(
          jsonEncode({
            'path': 'a b',
            'entries': [
              {'name': 'photos', 'dir': true, 'size': 0, 'mtime': 1700000000},
              {'name': 'שלום.txt', 'dir': false, 'size': 1234, 'mtime': 1700000000},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final entries = await api.list('a b');
    expect(seen.url.toString(), 'http://10.0.0.5:8095/api/files?path=a+b');
    expect(seen.headers['Authorization'], 'Bearer TOKEN');
    expect(entries.map((e) => e.name), ['photos', 'שלום.txt']);
    expect(entries.first.isDir, isTrue);
    expect(entries.last.size, 1234);
  });

  test('errors carry the agent message', () async {
    final api = FilesApi(
      'https://nas.example.ts.net/',
      () async => 'T',
      client: MockClient((r) async => http.Response('{"error": "not approved (role: pending)"}', 403)),
    );
    expect(
      () => api.list(''),
      throwsA(
        isA<FilesApiException>()
            .having((e) => e.status, 'status', 403)
            .having((e) => e.message, 'message', 'not approved (role: pending)'),
      ),
    );
    expect(api.uri('files', {'path': ''}).toString(), 'https://nas.example.ts.net/api/files?path');
  });

  test('no token: refused before any request', () async {
    var calls = 0;
    final api = FilesApi(
      'http://x:8095',
      () async => null,
      client: MockClient((r) async {
        calls++;
        return http.Response('', 200);
      }),
    );
    await expectLater(api.list(''), throwsA(isA<FilesApiException>()));
    expect(calls, 0);
  });

  test('helpers', () {
    expect(formatSize(500), '500 B');
    expect(formatSize(1536), '1.5 KB');
    expect(formatSize(200 * 1024 * 1024), '200 MB');
    expect(joinPath('', 'a'), 'a');
    expect(joinPath('a', 'b'), 'a/b');
    expect(parentPath('a/b/c'), 'a/b');
    expect(parentPath('a'), '');
  });

  test('files address: setting, else reported NAS IP, else the NAS IP setting', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await AppSettings.load();
    s.nasIp = '192.168.1.100';
    expect(s.filesBaseUrl(), 'http://192.168.1.100:8095');
    expect(s.filesBaseUrl('172.29.158.95'), 'http://172.29.158.95:8095');
    expect(s.filesBaseUrl('0.0.0.0'), 'http://192.168.1.100:8095');
    s.filesUrl = 'https://nas.example.ts.net';
    expect(s.filesBaseUrl('172.29.158.95'), 'https://nas.example.ts.net');
  });
}
