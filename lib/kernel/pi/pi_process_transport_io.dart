import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../bash_exe/bao_bash.dart';
import '../../network/network_proxy_io.dart';
import '../../network/tls.dart';
import '../../platform/child_process_registry.dart';
import 'pi_path_setting.dart';
import 'pi_permission_extension.dart';
import 'pi_transport.dart';

/// Pi's JSON-lines RPC process. One process owns one native Pi session.
class PiProcessTransport implements PiTransport, PiTaskHost {
  PiProcessTransport._(
    this._process,
    this.executable, {
    Future<void> Function()? cleanup,
  }) : _cleanup = cleanup ?? (() async {}) {
    _live.add(this);
    unawaited(registry.add(_process.pid));
    _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_line, onError: _stderr.add, onDone: _stdoutDone);
    _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_stderr.add);
    unawaited(_process.exitCode.then(_exited));
  }

  final Process _process;
  final String executable;
  final Future<void> Function() _cleanup;
  final List<String> _stderr = [];
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  int? _exitCode;
  bool _stdoutClosed = false;
  bool _closed = false;

  static final _live = <PiProcessTransport>{};

  @visibleForTesting
  static ChildProcessRegistry registry = ChildProcessRegistry(
    file: File('${Directory.systemTemp.path}/baocode-pi-processes.json'),
    recognizes: (command) =>
        command.contains('baocode-pi-permissions.ts') &&
        command.contains('--mode') &&
        command.contains('rpc'),
  );

  @visibleForTesting
  factory PiProcessTransport.forProcess(Process process) =>
      PiProcessTransport._(process, 'pi');

  static Future<PiTransport> start(PiLaunch launch) async {
    await registry.reaped;
    final executable = await resolvePiExecutable();
    if (!Directory(launch.cwd).existsSync()) {
      throw FileSystemException('Project folder does not exist', launch.cwd);
    }
    final extensionDir = await Directory.systemTemp.createTemp('baocode-pi-');
    if (!Platform.isWindows) {
      await Process.run('chmod', ['700', extensionDir.path]);
    }
    final extension = File('${extensionDir.path}/$piPermissionExtensionName');
    await extension.writeAsString(
      piExtensionSource(
        mcpUrl: launch.mcpUrl,
        switches: launch.switches,
        readablePaths: launch.readablePaths,
        additionalDirectories: launch.additionalDirectories,
        toolAllowlist: piWorkspaceTools(launch),
        allowedTools: piAllowedTools(launch.allowedTools),
        approvesAll: launch.approvesAll,
        planMode: launch.planMode,
      ),
      flush: true,
    );
    Future<void> cleanup() async {
      try {
        await extensionDir.delete(recursive: true);
      } on Object {
        // The process may already have removed it during shutdown.
      }
    }

    try {
      final proxy = await NetworkProxy.instance.environment();
      final certificates = await nodeCertificatesEnvironment({
        ...Platform.environment,
        ...proxy,
      });
      final bash = BaoBash.cliEnvironment({
        ...Platform.environment,
        ...proxy,
        ...certificates,
      });
      final args = <String>[
        ...piLaunchArguments(launch),
        '--extension',
        extension.path,
      ];
      final process = await Process.start(
        executable,
        args,
        workingDirectory: launch.cwd,
        environment: {
          ...proxy,
          ...certificates,
          ...bash,
          'BAOCODE_PI_PERMISSION': launch.permissionMode.launchValue,
        },
        includeParentEnvironment: true,
        // npm installs a .cmd shim on Windows; native executables do not
        // need cmd.exe (which would re-parse paths containing spaces).
        runInShell:
            Platform.isWindows && !executable.toLowerCase().endsWith('.exe'),
      );
      return PiProcessTransport._(process, executable, cleanup: cleanup);
    } on Object catch (error) {
      await cleanup();
      if (error is ProcessException) {
        throw ProcessException(
          'Could not start Pi ($executable). Install @earendil-works/pi-coding-agent or set pi.path.',
          error.arguments,
          error.errorCode.toString(),
        );
      }
      rethrow;
    }
  }

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  void _line(String line) {
    if (line.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) _messages.add(decoded);
    } on FormatException {
      _stderr.add(line);
    }
  }

  void _stdoutDone() {
    _stdoutClosed = true;
    _finish();
  }

  void _exited(int code) {
    _exitCode = code;
    _live.remove(this);
    unawaited(registry.remove(_process.pid));
    unawaited(_cleanup());
    _finish();
  }

  void _finish() {
    if (_exitCode == null || !_stdoutClosed || _messages.isClosed) return;
    _messages.add({
      'type': 'baocode_process_exit',
      'code': _exitCode,
      'detail': _stderr.join('\n'),
    });
    _messages.close();
  }

  @override
  void write(Map<String, Object?> message) {
    if (_exitCode != null || _closed) return;
    try {
      _process.stdin.writeln(jsonEncode(message));
    } on StateError {
      // The exit event follows.
    }
  }

  @override
  Future<String?> readTextFile(String path) async {
    try {
      return await File(path).readAsString();
    } on Object {
      return null;
    }
  }

  @override
  Future<void> writeTextFile(String path, String text) async {
    final file = File(path);
    if (!await file.exists()) await file.writeAsString(text, flush: true);
  }

  @override
  Future<({String text, int nextOffset})> readTextRange(
    String path,
    int offset,
    int maxBytes,
  ) async {
    try {
      final file = File(path);
      if (!await file.exists()) return (text: '', nextOffset: offset);
      final handle = await file.open();
      try {
        final length = await handle.length();
        if (offset >= length) return (text: '', nextOffset: offset);
        await handle.setPosition(offset);
        final count = math.min(maxBytes, length - offset);
        final bytes = await handle.read(count);
        return (
          text: utf8.decode(bytes, allowMalformed: true),
          nextOffset: offset + bytes.length,
        );
      } finally {
        await handle.close();
      }
    } on Object {
      return (text: '', nextOffset: offset);
    }
  }

  @override
  Future<void> get stopped => _process.exitCode.then((_) {});

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_process.stdin.close().catchError((_) {}));
    if (Platform.isWindows) {
      unawaited(_endTree());
    } else {
      _process.kill();
    }
  }

  Future<void> _endTree() async {
    final ended = await _process.exitCode
        .timeout(const Duration(seconds: 1))
        .then((_) => true, onError: (Object _) => false);
    if (ended) return;
    try {
      await Process.run('taskkill', ['/pid', '${_process.pid}', '/T', '/F']);
    } on ProcessException {
      _process.kill();
    }
  }

  static Future<void> stopAll() async {
    for (final transport in [..._live]) {
      transport.close();
    }
    await Future.wait([
      for (final transport in [..._live]) transport.stopped,
    ]);
  }
}

/// The configured executable, else Pi's npm shim or PATH entry.
Future<String> resolvePiExecutable() async {
  final configured = PiPathSetting.current();
  if (configured != null) return configured;
  if (Platform.isWindows) {
    final npm = File('${Platform.environment['APPDATA']}/npm/pi.cmd');
    if (await npm.exists()) return npm.path;
  }
  return 'pi';
}
