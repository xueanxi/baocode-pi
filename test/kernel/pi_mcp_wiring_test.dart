import 'dart:io';

import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/pi/pi_mcp_server.dart';
import 'package:baocode/kernel/pi/pi_transport.dart';
import 'package:baocode/remote/remote_pi.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('real Pi loads BaoCode MCP extension and answers RPC', () async {
    if (Platform.environment['BAOCODE_RUN_PI_SMOKE'] != '1') {
      markTestSkipped('Set BAOCODE_RUN_PI_SMOKE=1 to run the real Pi smoke');
      return;
    }
    const tool = ClaudeSdkTool(
      name: 'pi_smoke_echo',
      description: 'Echo',
      inputSchema: {'type': 'object'},
      run: _unused,
    );
    ClaudeSdkTools.register(tool);
    addTearDown(() => ClaudeSdkTools.unregister(tool.name));
    addTearDown(() => PiMcpServer.current.stop());
    final transport = await startPi(
      PiLaunch(cwd: Directory.current.path, mcpSession: 'real-smoke'),
    );
    addTearDown(transport.close);
    final messages = <Map<String, Object?>>[];
    final subscription = transport.messages.listen(messages.add);
    addTearDown(subscription.cancel);
    transport.write({'id': 'smoke-state', 'type': 'get_state'});
    final response = await transport.messages
        .firstWhere((message) => message['id'] == 'smoke-state')
        .timeout(const Duration(seconds: 30));
    expect(response['success'], isTrue, reason: '$response');
    expect(
      messages.where((message) => message['type'] == 'extension_error'),
      isEmpty,
    );
    transport.write({
      'id': 'smoke-rename',
      'type': 'set_session_name',
      'name': 'BaoCode smoke',
    });
    final renamed = await transport.messages
        .firstWhere((message) => message['id'] == 'smoke-rename')
        .timeout(const Duration(seconds: 30));
    expect(renamed['success'], isTrue, reason: '$renamed');
    transport.write({'id': 'smoke-state-named', 'type': 'get_state'});
    final named = await transport.messages
        .firstWhere((message) => message['id'] == 'smoke-state-named')
        .timeout(const Duration(seconds: 30));
    expect(
      ((named['data'] as Map?)?['sessionName']),
      'BaoCode smoke',
      reason: '$named',
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}

Future<Object> _unused(Map<String, Object?> input, ClaudeSdkCall call) async =>
    '';
