import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/client.dart';
import 'package:baocode/kernel/pi/pi_session_catalog.dart';
import 'package:baocode/kernel/pi/pi_session_catalog_io.dart';
import 'package:flutter_test/flutter_test.dart';

class _Client implements RemoteClient {
  _Client(this.projects);

  final List<Map<String, Object?>> projects;
  final deleted = <String>[];

  @override
  Future<List<Map<String, Object?>>> piProjects() async => projects;

  @override
  Future<String> realPath(String path) async => '/real/project';

  @override
  Future<void> piDelete(String id) async => deleted.add(id);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  test('writes a forked Pi session with only entries before the cut', () async {
    final dir = await Directory.systemTemp.createTemp('bao-pi-fork-');
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/source.jsonl');
    await source.writeAsString(
      '${jsonEncode({'type': 'session', 'version': 3, 'id': 'source', 'cwd': '/project'})}\n',
    );
    final branch = <Map<String, Object?>>[
      {
        'type': 'message',
        'id': 'u1',
        'parentId': null,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'first'},
          ],
        },
      },
      {
        'type': 'message',
        'id': 'u2',
        'parentId': 'u1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'second'},
          ],
        },
      },
    ];

    final path = await PiSessionStorage().forkFile(
      source.path,
      into: '00000000-0000-4000-8000-000000000001',
      cwd: '/project',
      branch: branch,
      before: 'u2',
      title: 'A fork',
    );

    final lines = await File(path).readAsLines();
    final entries = lines.map(jsonDecode).cast<Map<String, Object?>>().toList();
    expect(entries.first['parentSession'], source.path);
    expect(entries[1]['id'], 'u1');
    expect(entries.last['type'], 'session_info');
    expect(entries.last['parentId'], 'u1');
    expect(entries.last['name'], 'A fork');
    expect(entries.where((entry) => entry['id'] == 'u2'), isEmpty);
    final sessions = await PiSessionStorage(root: dir).sessionsIn('/project');
    final forked = sessions.singleWhere(
      (session) => session.id == '00000000-0000-4000-8000-000000000001',
    );
    expect(forked.title, 'A fork');
  });

  test(
    'moves Pi sessions to a relocated project without losing them',
    () async {
      final dir = await Directory.systemTemp.createTemp('bao-pi-move-');
      addTearDown(() => dir.delete(recursive: true));
      Future<void> session(String id, String cwd) async {
        await File('${dir.path}/$id.jsonl').writeAsString(
          '${jsonEncode({'type': 'session', 'id': id, 'cwd': cwd})}\n'
          '${jsonEncode({
            'type': 'message',
            'id': '$id-u1',
            'message': {'role': 'user', 'content': 'Keep me'},
          })}',
        );
      }

      await session('old', '/old/project');
      await session('other', '/other/project');
      final storage = PiSessionStorage(root: dir);

      expect(await storage.moveSessions('/old/project', '/new/project'), 1);
      expect(await storage.sessionsIn('/old/project'), isEmpty);
      expect((await storage.sessionsIn('/new/project')).single.id, 'old');
      expect((await storage.sessionsIn('/other/project')).single.id, 'other');
      expect(
        await File('${dir.path}/old.jsonl').readAsLines(),
        contains(contains('Keep me')),
      );
      expect(
        () => PiCatalog().moveSessions('ssh://host/old', '/new/project'),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'matches remote Pi sessions by real path and deletes them on the host',
    () async {
      final client = _Client([
        {
          'path': '/real/project',
          'sessions': [
            {
              'id': 's1',
              'title': 'Remote Pi',
              'updatedAt': '2026-01-01T00:00:00.000Z',
              'cwd': '/real/project',
              'path': '/home/me/.pi/agent/sessions/s1.jsonl',
            },
          ],
        },
      ]);
      final catalog = PiCatalog(connect: (_) async => client);
      final sessions = await catalog.sessionsIn('ssh://host/tmp/link');
      expect(sessions.single.id, 's1');
      expect(sessions.single.cwd, 'ssh://host/real/project');
      expect(sessions.single.path, '/home/me/.pi/agent/sessions/s1.jsonl');

      await catalog.deleteIn('s1', 'ssh://host/tmp/link');
      expect(client.deleted, ['s1']);
    },
  );
}
