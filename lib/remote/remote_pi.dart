import 'dart:async';
import 'dart:convert';

import 'package:bao_remote/client.dart';
import 'package:flutter/foundation.dart';

import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/pi/pi_mcp_server.dart';
import '../kernel/pi/pi_permission_extension.dart';
import '../kernel/pi/pi_process_transport.dart';
import '../kernel/pi/pi_transport.dart';
import 'port_forwards.dart';
import 'remote_location.dart';
import 'remote_proxy.dart';
import 'ssh_host.dart';

/// Pi where the project is: this machine, or the SSH host's own Pi install.
Future<PiTransport> startPi(PiLaunch launch) async {
  final host = RemoteLocation.hostOf(launch.cwd);
  if (!launch.exposeMcp || !ClaudeSdkTools.any) {
    return _startWithoutMcp(host, launch);
  }
  PiMcpServer? mcp;
  try {
    mcp = await PiMcpServer.current.start();
  } on Object {
    // The chat kernel must still work where loopback sockets are unavailable;
    // only BaoCode's optional in-app MCP tools are lost.
  }
  if (mcp == null) return _startWithoutMcp(host, launch);
  final route = PiMcpServer.registerAsk(
    launch.mcpSession,
    launch.onMcpAsk ?? (_) async => null,
  );
  RemoteForward? forward;
  try {
    if (host == null) {
      final process = await startPiProcess(
        launch.copyWith(mcpUrl: piMcpUrl(mcp, launch).toString()),
      );
      _releaseMcpRoute(process, launch.mcpSession, route);
      return process;
    }
    final ssh = SshHosts.instance[host];
    final client = await ssh.ready;
    forward = await forwardOrNull(() => client.forward(mcp!.port));
    if (forward == null) {
      PiMcpServer.unregisterAsk(launch.mcpSession, route);
      return await _startWithoutMcp(host, launch);
    }
    final activeForward = forward;
    final process = await RemotePiTransport.start(
      ssh,
      launch.copyWith(
        mcpUrl: piMcpUrl(
          mcp,
          launch,
          remotePort: activeForward.remotePort,
        ).toString(),
      ),
    );
    _releaseMcpRoute(process, launch.mcpSession, route);
    unawaited(process.stopped.then((_) => activeForward.close()));
    return process;
  } on Object {
    PiMcpServer.unregisterAsk(launch.mcpSession, route);
    await forward?.close();
    rethrow;
  }
}

Future<PiTransport> _startWithoutMcp(String? host, PiLaunch launch) =>
    host == null
    ? startPiProcess(launch)
    : RemotePiTransport.start(SshHosts.instance[host], launch);

/// The MCP URL keeps the project's full location, including `ssh://`, so
/// tools resolve the same host and project as the conversation itself.
@visibleForTesting
Uri piMcpUrl(PiMcpServer mcp, PiLaunch launch, {int? remotePort}) => mcp.urlFor(
  launch.cwd,
  remotePort: remotePort,
  sessionId: launch.mcpSession,
);

/// The reverse forward for BaoCode's optional MCP bridge, or null when the
/// host refuses it. Pi itself must still start without the in-app tools.
@visibleForTesting
Future<RemoteForward?> forwardOrNull(
  Future<RemoteForward> Function() forward,
) async {
  try {
    return await forward();
  } on Object {
    return null;
  }
}

void _releaseMcpRoute(PiTransport transport, String session, Object route) {
  unawaited(
    transport.stopped.then((_) => PiMcpServer.unregisterAsk(session, route)),
  );
}

/// Pi's RPC process on a remote host. The wire format is identical to the
/// local transport; only process creation and teardown go through SSH.
class RemotePiTransport implements PiTransport, PiTaskHost {
  RemotePiTransport._(this._process, this._client) {
    _live.add(this);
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

  factory RemotePiTransport.forProcess(RemoteProcess process) =>
      RemotePiTransport._(process, null);

  final RemoteProcess _process;
  final RemoteClient? _client;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final List<String> _stderr = [];
  int? _exitCode;
  bool _stdoutClosed = false;

  static final _live = <RemotePiTransport>{};
  static int get running => _live.length;

  static Future<PiTransport> start(SshHost host, PiLaunch launch) async {
    final client = await host.ready;
    Map<String, String> proxy;
    try {
      proxy = await remoteProxyEnvironment(client);
    } on Object {
      proxy = const {};
    }
    final forwarded = await PortForwards.instance.remoteEnvironment(host.host);
    final process = await client.piStart(
      cwd: RemoteLocation.pathOf(launch.cwd),
      arguments: piLaunchArguments(launch),
      extension: piExtensionSource(
        mcpUrl: launch.mcpUrl,
        switches: launch.switches,
        readablePaths: launch.readablePaths,
        additionalDirectories: launch.additionalDirectories,
        toolAllowlist: piWorkspaceTools(launch),
        allowedTools: piAllowedTools(launch.allowedTools),
        approvesAll: launch.approvesAll,
        planMode: launch.planMode,
      ),
      permissionMode: launch.permissionMode.launchValue,
      environment: {...proxy, ...forwarded},
    );
    return RemotePiTransport._(process, client);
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
    if (code == RemoteProcess.lostExitCode) {
      _stderr.add('The connection to the remote host was lost.');
      _stdoutClosed = true;
    }
    _finish();
  }

  void _finish() {
    final code = _exitCode;
    if (code == null || !_stdoutClosed || _messages.isClosed) return;
    _messages
      ..add({
        'type': 'baocode_process_exit',
        'code': code,
        'detail': _stderr.join('\n'),
      })
      ..close();
  }

  @override
  void write(Map<String, Object?> message) {
    if (_exitCode != null) return;
    _process.write(utf8.encode('${jsonEncode(message)}\n'));
  }

  @override
  Future<String?> readTextFile(String path) async {
    final client = _client;
    if (client == null) return null;
    try {
      return utf8.decode(await client.readBytes(path));
    } on Object {
      return null;
    }
  }

  @override
  Future<({String text, int nextOffset})> readTextRange(
    String path,
    int offset,
    int maxBytes,
  ) async {
    final client = _client;
    if (client == null) return (text: '', nextOffset: offset);
    try {
      final range = await client.readRange(path, offset, maxBytes);
      return (
        text: utf8.decode(range.bytes, allowMalformed: true),
        nextOffset: offset + range.bytes.length,
      );
    } on Object {
      return (text: '', nextOffset: offset);
    }
  }

  @override
  Future<void> writeTextFile(String path, String text) async {
    final client = _client;
    if (client == null) return;
    try {
      await client.writeBytes('/', path, utf8.encode(text));
    } on Object {
      // A stop file already written is just as good.
    }
  }

  @override
  Future<void> get stopped => _process.exitCode.then((_) {});

  @override
  void close() {
    if (_exitCode != null) return;
    unawaited(_process.closeStdin());
    _process.kill();
  }

  static Future<void> stopAll() async {
    final live = [..._live];
    for (final transport in live) {
      transport.close();
    }
    await Future.wait([
      for (final transport in live)
        transport.stopped.timeout(
          const Duration(seconds: 3),
          onTimeout: () => transport._process.kill(force: true),
        ),
    ]);
  }
}
