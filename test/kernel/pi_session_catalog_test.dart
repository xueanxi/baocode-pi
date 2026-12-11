import 'package:bao_remote/client.dart';
import 'package:baocode/kernel/pi/pi_session_catalog.dart';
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
