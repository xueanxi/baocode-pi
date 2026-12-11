import '../agent_kernel.dart';
import 'pi_history.dart';

class PiSessionStorage {
  Future<List<ProjectRecord>> projects() async => const [];
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];
  Future<void> delete(String id) async {}
  Future<int> moveSessions(String from, String to) async => 0;
  Future<String> forkFile(
    String sourcePath, {
    required String into,
    required String cwd,
    required List<Map<String, Object?>> branch,
    String? before,
    required String title,
  }) async => throw UnsupportedError('Pi sessions require dart:io');
}

Future<List<PiHistoryRecord>> readPiHistory(SessionRecord session) async =>
    const [];
