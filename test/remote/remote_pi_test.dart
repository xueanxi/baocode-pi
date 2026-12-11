import 'dart:async';
import 'dart:convert';

import 'package:bao_remote/client.dart';
import 'package:baocode/kernel/pi/pi_auxiliary.dart';
import 'package:baocode/kernel/pi/pi_mcp_server.dart';
import 'package:baocode/kernel/pi/pi_transport.dart';
import 'package:baocode/remote/remote_pi.dart';
import 'package:flutter_test/flutter_test.dart';

class _Process implements RemoteProcess {
  final stdoutOut = StreamController<List<int>>();
  final stderrOut = StreamController<List<int>>();
  final exitedOut = Completer<int>();
  final written = <List<int>>[];
  void Function(List<int> bytes)? onWrite;
  bool killed = false;
  bool stdinClosed = false;

  @override
  int get pid => 42;

  @override
  Stream<List<int>> get stdout => stdoutOut.stream;

  @override
  Stream<List<int>> get stderr => stderrOut.stream;

  @override
  Future<int> get exitCode => exitedOut.future;

  @override
  void write(List<int> bytes) {
    written.add(bytes);
    onWrite?.call(bytes);
  }

  @override
  Future<void> closeStdin() async => stdinClosed = true;

  @override
  void kill({bool force = false}) {
    killed = true;
    if (!exitedOut.isCompleted) exitedOut.complete(0);
  }
}

void main() {
  test('remote Pi MCP URLs keep the ssh project location', () {
    const launch = PiLaunch(cwd: 'ssh://host/project', mcpSession: 'launch-a');
    final url = piMcpUrl(PiMcpServer.current, launch, remotePort: 1234);
    expect(url.queryParameters['cwd'], 'ssh://host/project');
    expect(url.queryParameters['session'], 'launch-a');
    expect(url.port, 1234);
  });

  test(
    'a refused reverse forward only drops the optional MCP bridge',
    () async {
      expect(
        await forwardOrNull(
          () async => throw StateError('forwarding disabled'),
        ),
        isNull,
      );
    },
  );

  test('one-shot auxiliary requests work over the remote Pi transport', () async {
    final process = _Process();
    process.onWrite = (bytes) {
      final command = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final type = command['type'];
      if (type == 'prompt') {
        process.stdoutOut.add(
          utf8.encode(
            '${jsonEncode({
              'id': command['id'],
              'type': 'response',
              'command': type,
              'success': true,
              'data': {'disposition': 'started'},
            })}\n',
          ),
        );
        process.stdoutOut.add(
          utf8.encode(
            '${jsonEncode({
              'type': 'message_update',
              'assistantMessageEvent': {'type': 'text_end', 'contentIndex': 0, 'content': 'Remote Pi answer'},
            })}\n',
          ),
        );
        process.stdoutOut.add(
          utf8.encode('${jsonEncode({'type': 'agent_settled'})}\n'),
        );
      } else {
        process.stdoutOut.add(
          utf8.encode(
            '${jsonEncode({
              'id': command['id'],
              'type': 'response',
              'command': type,
              'success': true,
              'data': {'models': const []},
            })}\n',
          ),
        );
      }
    };
    final transport = RemotePiTransport.forProcess(process);

    final answer = await askPi(
      'Answer briefly.',
      'Say hello.',
      cwd: 'ssh://host/project',
      transportFactory: (_) async => transport,
    );

    expect(answer, 'Remote Pi answer');
    expect(process.killed, isTrue);
    await process.stdoutOut.close();
    await process.stderrOut.close();
  });

  test(
    'remote Pi transport frames RPC messages like the local transport',
    () async {
      final process = _Process();
      final transport = RemotePiTransport.forProcess(process);
      final messages = <Map<String, Object?>>[];
      final subscription = transport.messages.listen(messages.add);

      process.stdoutOut.add(utf8.encode('{"type":"agent_start"}\n'));
      await pumpEventQueue();
      expect(messages.single['type'], 'agent_start');

      transport.write({'id': '1', 'type': 'get_state'});
      expect(jsonDecode(utf8.decode(process.written.single)), {
        'id': '1',
        'type': 'get_state',
      });

      transport.close();
      await transport.stopped;
      expect(process.stdinClosed, isTrue);
      expect(process.killed, isTrue);
      await subscription.cancel();
      await process.stdoutOut.close();
      await process.stderrOut.close();
    },
  );
}
