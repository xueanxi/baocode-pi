import '../agent_kernel.dart';
import 'pi_history.dart';

class PiSessionStorage {
  Future<List<ProjectRecord>> projects() async => const [];
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];
  Future<void> delete(String id) async {}
}

Future<List<PiHistoryRecord>> readPiHistory(SessionRecord session) async =>
    const [];
