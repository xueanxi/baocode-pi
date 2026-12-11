import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../claude/claude_environment.dart';
import '../platform/app_paths.dart';
import '../platform/windows_executable.dart';

/// Pi's executable, native sessions and the temporary permission extension
/// on a remote host. The RPC shapes mirror `SessionRecord` in the app.
class ServerPi {
  ServerPi({Directory? root}) : _rootOverride = root;

  final Directory? _rootOverride;

  static const pathVariable = 'BAOCODE_PI_PATH';

  static Future<String> locate(Map<String, String> environment) async {
    final named = environment[pathVariable];
    if (named != null && named.trim().isNotEmpty) return named.trim();
    if (Platform.isWindows) {
      final found = windowsExecutable('pi', environment);
      if (found != 'pi') return found;
      final result = await Process.run(
        'where.exe',
        ['pi'],
        environment: environment,
        includeParentEnvironment: false,
      );
      final first = const LineSplitter()
          .convert(utf8.decode(result.stdout as List<int>))
          .where((line) => line.trim().isNotEmpty)
          .firstOrNull;
      if (first != null) return first.trim();
    } else {
      final result = await Process.run(
        'which',
        ['pi'],
        environment: environment,
        includeParentEnvironment: false,
      );
      final first = const LineSplitter()
          .convert(utf8.decode(result.stdout as List<int>))
          .where((line) => line.trim().isNotEmpty)
          .firstOrNull;
      if (first != null) return first.trim();
      for (final candidate in [
        '/usr/local/bin/pi',
        '/opt/homebrew/bin/pi',
        p.join(AppPaths.home(environment), '.local', 'bin', 'pi'),
      ]) {
        if (File(candidate).existsSync()) return candidate;
      }
    }
    throw const FileSystemException(
      'Pi is not installed on this host. Install @earendil-works/pi-coding-agent or set BAOCODE_PI_PATH.',
    );
  }

  static Future<({String path, Future<void> Function() cleanup})>
  stageExtension(String source) async {
    final dir = await Directory.systemTemp.createTemp('baocode-pi-');
    if (!Platform.isWindows) {
      final result = await Process.run('chmod', ['700', dir.path]);
      if (result.exitCode != 0) {
        await dir.delete(recursive: true);
        throw const FileSystemException(
          'Could not protect the Pi extension directory',
        );
      }
    }
    final file = File(p.join(dir.path, 'baocode-pi-permissions.ts'));
    await file.writeAsString(source, flush: true);
    return (
      path: file.path,
      cleanup: () async {
        try {
          await dir.delete(recursive: true);
        } on Object {
          // Pi may already have removed it while shutting down.
        }
      },
    );
  }

  Future<Directory> _sessionRoot() async {
    final override = _rootOverride;
    if (override != null) return override;
    final environment = await ClaudeEnvironment.of();
    final home = AppPaths.home(environment);
    final configured = environment['PI_CODING_AGENT_SESSION_DIR'];
    if (configured != null && configured.isNotEmpty) {
      return Directory(
        p.isAbsolute(configured) ? configured : p.join(home, configured),
      );
    }
    final agent = environment['PI_CODING_AGENT_DIR'];
    return Directory(p.join(agent ?? p.join(home, '.pi', 'agent'), 'sessions'));
  }

  Future<List<Map<String, Object?>>> projects() async {
    final root = await _sessionRoot();
    if (!await root.exists()) return const [];
    final byProject = <String, List<Map<String, Object?>>>{};
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
      final session = await _read(entity);
      if (session == null) continue;
      byProject.putIfAbsent(session['cwd'] as String, () => []).add(session);
    }
    return [
      for (final entry in byProject.entries)
        {'path': entry.key, 'sessions': entry.value},
    ];
  }

  Future<List<Map<String, Object?>>> read(String path) async {
    final file = File(path);
    final rootPath = await _sessionRoot();
    final root = p.normalize(await rootPath.resolveSymbolicLinks());
    final resolved = p.normalize(await file.resolveSymbolicLinks());
    if (resolved != root && !p.isWithin(root, resolved)) {
      throw const FileSystemException(
        'Pi session is outside the session directory',
      );
    }
    final lines = await file.readAsLines();
    final entries = <Map<String, Object?>>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        final entry = jsonDecode(line);
        if (entry is Map) entries.add(entry.cast<String, Object?>());
      } on FormatException {
        // A process may be appending the final line.
      }
    }
    return entries;
  }

  Future<String> fork({
    required String path,
    required String cwd,
    required String into,
    required List<Map<String, Object?>> branch,
    String? before,
    required String title,
  }) async {
    final root = await _sessionRoot();
    final rootPath = p.normalize(await root.resolveSymbolicLinks());
    final source = File(path);
    final resolved = p.normalize(await source.resolveSymbolicLinks());
    if (resolved != rootPath && !p.isWithin(rootPath, resolved)) {
      throw const FileSystemException(
        'Pi session is outside the session directory',
      );
    }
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
          'parentId': kept.isEmpty ? null : kept.last['id'],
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
    final root = await _sessionRoot();
    if (!await root.exists()) return;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
      try {
        var found = false;
        await for (final line
            in entity
                .openRead()
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          final entry = jsonDecode(line);
          if (entry is Map && entry['type'] == 'session' && entry['id'] == id) {
            found = true;
            break;
          }
        }
        if (found) {
          await entity.delete();
          return;
        }
      } on Object {
        // Already gone or still being appended.
      }
    }
  }

  Future<Map<String, Object?>?> _read(File file) async {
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
      if (id == null || cwd == null || cwd.isEmpty) return null;
      final stat = await file.stat();
      return {
        'id': id,
        'title': title == null || title.isEmpty ? 'Pi session' : title,
        'updatedAt': stat.modified.toUtc().toIso8601String(),
        'cwd': cwd,
        'path': file.path,
      };
    } on Object {
      return null;
    }
  }
}
