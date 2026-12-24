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

  test('retired ThinkCentre selection resolves to the current Tailscale address', () async {
    SharedPreferences.setMockInitialValues({
      'filesUrl': 'http://100.64.0.11:8095',
      'savedFilesAddresses': '{"http://100.64.0.11:8095":"Old NAS","http://nas.local:8095":"Local NAS"}',
    });
    final settings = await AppSettings.load();
    expect(settings.filesCandidates('192.168.1.100'), ['http://192.168.1.100:8095', AppSettings.thinkCentreFilesUrl]);
    expect(settings.savedFilesAddresses, {'http://nas.local:8095': 'Local NAS'});
  });

  test('files addresses: the reported NAS IP first, then the setting (Tailscale), else the NAS IP setting', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await AppSettings.load();
    s.nasIp = '192.168.1.100';
    expect(s.filesCandidates(), ['http://192.168.1.100:8095']);
    expect(s.filesCandidates('192.168.1.95'), ['http://192.168.1.95:8095']);
    expect(s.filesCandidates('0.0.0.0'), ['http://192.168.1.100:8095']);
    s.filesUrl = 'http://100.64.0.10:8095';
    expect(s.filesCandidates('192.168.1.95'), ['http://192.168.1.95:8095', 'http://100.64.0.10:8095']);
    expect(s.filesCandidates(), ['http://100.64.0.10:8095', 'http://192.168.1.100:8095']);
    s.filesUrl = 'http://192.168.1.95:8095'; // the same as the reported one: asked once
    expect(s.filesCandidates('192.168.1.95'), ['http://192.168.1.95:8095']);
  });

  group('first reachable agent', () {
    MockClient agents(Map<String, Duration?> hosts) => MockClient((r) async {
      expect(r.url.path, '/api/health');
      final delay = hosts[r.url.host];
      if (delay == null) throw http.ClientException('unreachable');
      await Future<void>.delayed(delay);
      return http.Response('{"ok": true}', 200);
    });

    test('prefers the first address that answers', () async {
      final c = agents({'10.0.0.5': Duration.zero, '100.1.2.3': Duration.zero});
      expect(
        await firstReachableAgent(['http://10.0.0.5:8095', 'http://100.1.2.3:8095'], client: c),
        'http://10.0.0.5:8095',
      );
    });

    test('skips an address that fails or is too slow, without waiting past the timeout', () async {
      final c = agents({'10.0.0.5': const Duration(seconds: 5), '100.1.2.3': Duration.zero});
      final watch = Stopwatch()..start();
      final url = await firstReachableAgent(
        ['http://10.0.0.5:8095', 'http://100.1.2.3:8095'],
        client: c,
        timeout: const Duration(milliseconds: 200),
      );
      expect(url, 'http://100.1.2.3:8095');
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(
        await firstReachableAgent(['http://10.9.9.9:8095', 'http://100.1.2.3:8095'], client: c),
        'http://100.1.2.3:8095',
      );
    });

    test('null when none answers', () async {
      final c = agents({});
      expect(await firstReachableAgent(['http://10.0.0.5:8095'], client: c), isNull);
      expect(await firstReachableAgent([], client: c), isNull);
    });
  });
}
