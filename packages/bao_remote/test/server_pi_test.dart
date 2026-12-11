import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late ServerPi pi;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('baocode-server-pi-');
    pi = ServerPi(root: dir);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('lists, reads and deletes native Pi sessions', () async {
    final file = File(p.join(dir.path, 'session.jsonl'));
    await file.writeAsString(
      [
        jsonEncode({
          'type': 'session',
          'id': 's1',
          'cwd': '/project',
          'timestamp': '2026-01-01T00:00:00Z',
        }),
        jsonEncode({
          'type': 'session_info',
          'id': 'info',
          'name': 'Named session',
          'timestamp': '2026-01-01T00:00:01Z',
        }),
        jsonEncode({
          'type': 'message',
          'id': 'm1',
          'timestamp': '2026-01-01T00:00:02Z',
          'message': {'role': 'user', 'content': 'First prompt'},
        }),
      ].join('\n'),
    );

    final projects = await pi.projects();
    expect(projects.single['path'], '/project');
    final session = (projects.single['sessions'] as List).single as Map;
    expect(session['id'], 's1');
    expect(session['title'], 'Named session');
    expect((await pi.read(file.path)).last['message'], isA<Map>());

    await pi.delete('s1');
    expect(await file.exists(), isFalse);
  });

  test('forks only the requested active branch prefix', () async {
    final source = File(p.join(dir.path, 'source.jsonl'));
    await source.writeAsString(
      jsonEncode({'type': 'session', 'id': 's1', 'cwd': '/project'}),
    );
    final branch = <Map<String, Object?>>[
      {'type': 'message', 'id': 'u1', 'parentId': null},
      {'type': 'message', 'id': 'u2', 'parentId': 'u1'},
    ];

    final path = await pi.fork(
      path: source.path,
      cwd: '/project',
      into: 'fork-id',
      branch: branch,
      before: 'u2',
      title: 'Fork',
    );

    final entries = (await pi.read(path)).cast<Map<String, Object?>>();
    expect(entries.first['id'], 'fork-id');
    expect(entries[1]['id'], 'u1');
    expect(entries.last['name'], 'Fork');
    expect(entries.any((entry) => entry['id'] == 'u2'), isFalse);
  });

  test(
    'stages the permission extension in a private removable directory',
    () async {
      final staged = await ServerPi.stageExtension('export default () => {};');
      try {
        expect(await File(staged.path).exists(), isTrue);
        if (!Platform.isWindows) {
          final stat = await Directory(p.dirname(staged.path)).stat();
          expect(stat.mode & 0x1ff, 448);
        }
      } finally {
        await staged.cleanup();
      }
      expect(await File(staged.path).exists(), isFalse);
    },
  );
}
