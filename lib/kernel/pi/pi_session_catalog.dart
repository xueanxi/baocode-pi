import 'dart:convert';

import 'package:bao_remote/client.dart';

import '../../remote/remote_location.dart';
import '../../remote/ssh_host.dart';
import '../agent_kernel.dart';
import 'pi_history.dart';
import 'pi_session_catalog_stub.dart'
    if (dart.library.io) 'pi_session_catalog_io.dart'
    as platform;

typedef PiHistoryReader = Future<List<PiHistoryRecord>> Function(SessionRecord);
typedef PiRemoteConnect = Future<RemoteClient> Function(String host);
typedef PiForkSession = Future<String> Function({
  required String cwd,
  required SessionRecord session,
  required String into,
  required List<Map<String, Object?>> branch,
  String? before,
  required String title,
});

/// Pi keeps one JSONL file per conversation. Local files are read directly;
/// remote projects use the host's Pi session RPCs.
class PiCatalog implements SessionCatalog, MovesSessions, DeletesSessionIn {
  PiCatalog({platform.PiSessionStorage? storage, PiRemoteConnect? connect})
    : _storage = storage ?? platform.PiSessionStorage(),
      _connect = connect ?? _defaultConnect;

  final platform.PiSessionStorage _storage;
  final PiRemoteConnect _connect;

  static Future<RemoteClient> _defaultConnect(String host) =>
      SshHosts.instance[host].ready;
  static final Map<String, String> _hostOf = {};

  @override
  Future<List<ProjectRecord>> projects() => _storage.projects();

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    final host = RemoteLocation.hostOf(cwd);
    if (host == null) return _storage.sessionsIn(cwd);
    final client = await _connect(host);
    final paths = RemoteLocation.pathsFor(cwd);
    final wanted = paths.normalize(RemoteLocation.pathOf(cwd));
    String? real;
    try {
      real = paths.normalize(await client.realPath(wanted));
    } on Object {
      // The folder may be gone; the recorded path can still match.
    }
    bool same(String value) =>
        paths.equals(paths.normalize(value), wanted) ||
        (real != null && paths.equals(paths.normalize(value), real));
    final sessions = <SessionRecord>[];
    for (final project in await client.piProjects()) {
      final projectPath = project['path'];
      if (projectPath is! String || !same(projectPath)) continue;
      final raw = project['sessions'];
      if (raw is! List) continue;
      for (final value in raw.whereType<Map>()) {
        final id = value['id'];
        final sessionCwd = value['cwd'];
        final updated = DateTime.tryParse('${value['updatedAt']}');
        if (id is! String || sessionCwd is! String || updated == null) continue;
        final session = SessionRecord(
          id: id,
          title: value['title'] is String
              ? value['title'] as String
              : 'Pi session',
          updatedAt: updated,
          cwd: RemoteLocation.of(host, sessionCwd),
          path: value['path'] is String ? value['path'] as String : null,
        );
        _hostOf[id] = host;
        sessions.add(session);
      }
    }
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sessions;
  }

  @override
  Future<int> moveSessions(String from, String to) {
    if (RemoteLocation.hostOf(from) != null ||
        RemoteLocation.hostOf(to) != null) {
      throw UnsupportedError('Pi sessions are only moved on this machine');
    }
    return _storage.moveSessions(from, to);
  }

  @override
  Future<void> delete(String id) => _delete(id, _hostOf[id]);

  @override
  Future<void> deleteIn(String id, String cwd) =>
      _delete(id, RemoteLocation.hostOf(cwd) ?? _hostOf[id]);

  Future<void> _delete(String id, String? host) async {
    if (host == null) return _storage.delete(id);
    final client = await _connect(host);
    await client.piDelete(id);
    _hostOf.remove(id);
  }
}

Future<List<PiHistoryRecord>> readPiHistory(SessionRecord session) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host != null && path != null) {
    final client = await SshHosts.instance[host].ready;
    return decodePiHistory([
      for (final entry in await client.piRead(path)) jsonEncode(entry),
    ]);
  }
  return platform.readPiHistory(session);
}

/// Copies the authoritative active branch into a new Pi session file. The
/// running RPC supplies [branch] so the append-only file's last line is never
/// mistaken for the current leaf.
Future<String> forkPiSession({
  required String cwd,
  required SessionRecord session,
  required String into,
  required List<Map<String, Object?>> branch,
  String? before,
  required String title,
}) async {
  final host = RemoteLocation.hostOf(cwd);
  final path = session.path;
  if (host != null) {
    if (path == null) throw ArgumentError('Pi session has no file');
    final client = await SshHosts.instance[host].ready;
    return client.piFork(
      path: path,
      cwd: RemoteLocation.pathOf(cwd),
      into: into,
      branch: branch,
      before: before,
      title: title,
    );
  }
  if (path == null) throw ArgumentError('Pi session has no file');
  return platform.PiSessionStorage().forkFile(
    path,
    into: into,
    cwd: cwd,
    branch: branch,
    before: before,
    title: title,
  );
}
