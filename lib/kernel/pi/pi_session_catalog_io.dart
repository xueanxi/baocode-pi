import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../agent_kernel.dart';
import 'pi_history.dart';

/// Reads Pi's native session directory without starting the CLI.
class PiSessionStorage {
  PiSessionStorage({Directory? root}) : _root = root;

  final Directory? _root;

  Directory get root => _root ?? _defaultRoot;

  Directory get _defaultRoot {
    final env = Platform.environment;
    final session = env['PI_CODING_AGENT_SESSION_DIR'];
    if (session != null && session.isNotEmpty) return Directory(session);
    final agent = env['PI_CODING_AGENT_DIR'];
    return Directory(
      p.join(agent ?? p.join(_home, '.pi', 'agent'), 'sessions'),
    );
  }

  static String get _home =>
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      Directory.current.path;

  Future<List<ProjectRecord>> projects() async {
    if (!await root.exists()) return const [];
    final byProject = <String, List<SessionRecord>>{};
    await for (final file
        in root.list(recursive: true).where((e) => e is File)) {
      if (file is! File || !file.path.endsWith('.jsonl')) continue;
      final session = await _read(file);
      if (session == null) continue;
      byProject.putIfAbsent(session.cwd, () => []).add(session);
    }
    final records =
        [
          for (final entry in byProject.entries)
            ProjectRecord(
              path: entry.key,
              sessions: entry.value
                ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)),
            ),
        ]..sort(
          (a, b) => (b.updatedAt ?? DateTime(0)).compareTo(
            a.updatedAt ?? DateTime(0),
          ),
        );
    return records;
  }

  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    if (!await root.exists()) return const [];
    final wanted = _key(cwd);
    final sessions = <SessionRecord>[];
    await for (final file
        in root.list(recursive: true).where((e) => e is File)) {
      if (file is! File || !file.path.endsWith('.jsonl')) continue;
      final session = await _read(file);
      if (session != null && _key(session.cwd) == wanted) sessions.add(session);
    }
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sessions;
  }

  Future<int> moveSessions(String from, String to) async {
    if (!await root.exists()) return 0;
    final wanted = _key(from);
    var moved = 0;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
      final session = await _read(entity);
      if (session == null || _key(session.cwd) != wanted) continue;
      final lines = await entity.readAsLines();
      if (lines.isEmpty) continue;
      final Object? header;
      try {
        header = jsonDecode(lines.first);
      } on FormatException {
        continue;
      }
      if (header is! Map || header['type'] != 'session') continue;
      lines[0] = jsonEncode({...header.cast<String, Object?>(), 'cwd': to});
      final temp = File('${entity.path}.moving');
      try {
        await temp.writeAsString('${lines.join('\n')}\n', flush: true);
        await temp.rename(entity.path);
        moved++;
      } on Object {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    }
    return moved;
  }

  Future<SessionRecord?> _read(File file) async {
    try {
      String? id;
      String? cwd;
      String? title;
      await for (final line
          in file
              .openRead()
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        final Object? entry;
        try {
          entry = jsonDecode(line);
        } on FormatException {
          continue;
        }
        if (entry is! Map) continue;
        if (entry['type'] == 'session') {
          id = entry['id'] as String?;
          cwd = entry['cwd'] as String?;
        } else if (entry['type'] == 'session_info' && entry['name'] is String) {
          title = entry['name'] as String;
        } else if (title == null && entry['type'] == 'message') {
          final message = entry['message'];
          if (message is Map && message['role'] == 'user') {
            final content = message['content'];
            if (content is String && content.trim().isNotEmpty) {
              title = content.trim().split('\n').first;
            } else if (content is List) {
              final text = content
                  .whereType<Map>()
                  .where((part) => part['type'] == 'text')
                  .map((part) => '${part['text'] ?? ''}')
                  .join(' ')
                  .trim();
              if (text.isNotEmpty) title = text.split('\n').first;
            }
          }
        }
      }
      final stat = await file.stat();
      if (id == null || cwd == null || cwd.isEmpty) return null;
      return SessionRecord(
        id: id,
        title: title == null || title.isEmpty ? 'Pi session' : title,
        updatedAt: stat.modified,
        cwd: cwd,
        path: file.path,
      );
    } on Object {
      return null;
    }
  }

  Future<String> forkFile(
    String sourcePath, {
    required String into,
    required String cwd,
    required List<Map<String, Object?>> branch,
    String? before,
    required String title,
  }) async {
    final source = File(sourcePath);
    final cut = before == null
        ? branch.length
        : branch.indexWhere((entry) => entry['id'] == before);
    if (before != null && cut < 0) {
      throw ArgumentError('The fork point is not on the active branch');
    }
    final kept = branch.sublist(0, cut);
    final now = DateTime.now().toUtc();
    final file = File(
      p.join(
        source.parent.path,
        '${now.toIso8601String().replaceAll(':', '-')}_$into.jsonl',
      ),
    );
    final parentId = kept.isEmpty ? null : kept.last['id'];
    final sink = file.openWrite();
    try {
      sink.writeln(
        jsonEncode({
          'type': 'session',
          'version': 3,
          'id': into,
          'timestamp': now.toIso8601String(),
          'cwd': cwd,
          'parentSession': source.path,
        }),
      );
      for (final entry in kept) {
        sink.writeln(jsonEncode(entry));
      }
      sink.writeln(
        jsonEncode({
          'type': 'session_info',
          'id': into.length <= 8 ? into : into.substring(0, 8),
          'parentId': parentId,
          'timestamp': now.toIso8601String(),
          'name': title,
        }),
      );
      await sink.flush();
    } on Object {
      await sink.close();
      if (await file.exists()) await file.delete();
      rethrow;
    }
    await sink.close();
    return file.path;
  }

  Future<void> delete(String id) async {
    if (!await root.exists()) return;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
      try {
        final first = await entity
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
        final entry = jsonDecode(first);
        if (entry is Map && entry['type'] == 'session' && entry['id'] == id) {
          await entity.delete();
          return;
        }
      } on Object {
        // A session being appended or already removed is left alone.
      }
    }
  }

  static String _key(String path) =>
      p.normalize(p.absolute(path)).replaceAll('\\', '/').toLowerCase();
}

Future<List<PiHistoryRecord>> readPiHistory(SessionRecord session) async {
  final path = session.path;
  if (path == null) return const [];
  try {
    return decodePiHistory(await File(path).readAsLines());
  } on Object {
    return const [];
  }
}
