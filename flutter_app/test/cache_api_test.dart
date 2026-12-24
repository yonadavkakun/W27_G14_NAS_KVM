import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_nas/core/cache_api.dart';
import 'package:home_nas/core/files_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// What the board serves: the tree the NAS agent sent, and its list of cached copies.
final tree = {
  'generated': 1765000000,
  'folders': {'uid-bob': 'Bob', 'uid-alice': 'Alice'},
  'entries': [
    {'path': 'Alice', 'dir': true, 'size': 0, 'mtime': 1},
    {'path': 'Bob', 'dir': true, 'size': 0, 'mtime': 1},
    {'path': 'Bob/photos', 'dir': true, 'size': 0, 'mtime': 1},
    {'path': 'Bob/photos/cat.jpg', 'dir': false, 'size': 300, 'mtime': 50},
    {'path': 'Bob/notes.txt', 'dir': false, 'size': 10, 'mtime': 60},
    {'path': 'Bob/old.txt', 'dir': false, 'size': 7, 'mtime': 70},
    {'path': 'Bob/big.mp4', 'dir': false, 'size': 999999, 'mtime': 80},
  ],
};
final list = [
  {'path': 'Bob/photos/cat.jpg', 'size': 300, 'mtime': 50},
  {'path': 'Bob/old.txt', 'size': 7, 'mtime': 69}, // an older copy: not the same file any more
];

void main() {
  final t = CacheTree.fromJson(tree, list);

  test('lists one folder, folders first', () {
    expect(t.list('').map((e) => e.name), ['Alice', 'Bob']);
    expect(t.list('Bob').map((e) => e.name), ['photos', 'big.mp4', 'notes.txt', 'old.txt']);
    expect(t.list('Bob/photos').single.size, 300);
    expect(t.hasFolder('Bob/photos'), isTrue);
    expect(t.hasFolder('Bob/nothing'), isFalse);
  });

  test('cached only when the copy matches the file', () {
    expect(t.isCached('Bob/photos/cat.jpg'), isTrue);
    expect(t.isCached('Bob/notes.txt'), isFalse); // not on the board
    expect(t.isCached('Bob/old.txt'), isFalse); // changed on the NAS since
  });

  test('a family member\'s folder', () {
    expect(t.folderOf('uid-bob'), 'Bob');
    expect(t.folderOf('someone-new'), isNull);
    expect(t.generated, DateTime.fromMillisecondsSinceEpoch(1765000000 * 1000));
  });

  test('client: tree + list, read token, 404 for a file that is not cached', () async {
    final seen = <Uri>[];
    final client = MockClient((req) async {
      seen.add(req.url);
      return switch (req.url.path) {
        '/cache/tree' => http.Response(jsonEncode(tree), 200),
        '/cache/list' => http.Response(jsonEncode(list), 200),
        '/cache/file' when req.url.queryParameters['path'] == 'Bob/photos/cat.jpg' => http.Response('JPEG', 200),
        _ => http.Response('{"error":"not cached"}', 404),
      };
    });
    final api = CacheApi('http://board:81', readToken: 'r1', client: client);
    final loaded = await api.load();
    expect(loaded.isCached('Bob/photos/cat.jpg'), isTrue);
    expect(seen.every((u) => u.queryParameters['auth'] == 'r1'), isTrue);
    final r = await api.download('Bob/photos/cat.jpg');
    expect(await r.stream.bytesToString(), 'JPEG');
    expect(seen.last.queryParameters['path'], 'Bob/photos/cat.jpg');
    await expectLater(
      api.download('Bob/notes.txt'),
      throwsA(isA<FilesApiException>().having((e) => e.status, 'status', 404)),
    );
  });

  test('no token: no auth parameter', () {
    expect(CacheApi('http://board:81/').uri('tree').toString(), 'http://board:81/cache/tree');
  });
}
