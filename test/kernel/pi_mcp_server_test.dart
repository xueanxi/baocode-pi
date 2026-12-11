import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/pi/pi_mcp_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() => HttpOverrides.global = null);

  test('rotates launch capabilities when the bridge restarts', () async {
    final server = await PiMcpServer.current.start();
    final old = server.urlFor(r'C:\work', sessionId: 'session-a');
    await PiMcpServer.current.stop();
    await PiMcpServer.current.start();
    final current = server.urlFor(r'C:\work', sessionId: 'session-a');
    expect(
      current.queryParameters['token'],
      isNot(old.queryParameters['token']),
    );
    final client = HttpClient();
    addTearDown(client.close);
    final request = await client.postUrl(old.replace(port: current.port));
    request.write('{}');
    final response = await request.close();
    await response.drain<void>();
    expect(response.statusCode, HttpStatus.unauthorized);
  });

  test('rejects MCP requests without the launch capability token', () async {
    final server = await PiMcpServer.current.start();
    final client = HttpClient();
    addTearDown(client.close);
    for (final url in [
      server.urlFor(r'C:\work').replace(queryParameters: {'cwd': r'C:\work'}),
      server
          .urlFor(r'C:\work', sessionId: 'session-a')
          .replace(
            queryParameters: {
              'cwd': r'C:\work',
              'session': 'session-b',
              'token': server
                  .urlFor(r'C:\work', sessionId: 'session-a')
                  .queryParameters['token']!,
            },
          ),
    ]) {
      final request = await client.postUrl(url);
      request.headers.contentType = ContentType.json;
      request.write('{}');
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, HttpStatus.unauthorized);
    }
  });

  test('routes an MCP tool confirmation to its launching Pi session', () async {
    const tool = ClaudeSdkTool(
      name: 'pi_test_approval',
      description: 'Asks for approval',
      inputSchema: {'type': 'object'},
      run: _approve,
    );
    ClaudeSdkTools.register(tool);
    addTearDown(() => ClaudeSdkTools.unregister(tool.name));
    const request = ApprovalRequest(
      id: 'original',
      title: 'Allow probe?',
      toolName: 'probe',
      preview: TextPreview('probe'),
    );
    ApprovalRequest? asked;
    final oldRoute = PiMcpServer.registerAsk(
      'session-a',
      (_) async => ApprovalDecision.deny,
    );
    PiMcpServer.registerAsk('session-a', (incoming) async {
      asked = incoming;
      return ApprovalDecision.allowOnce;
    });
    PiMcpServer.unregisterAsk('session-a', oldRoute);
    addTearDown(() => PiMcpServer.unregisterAsk('session-a'));
    final server = await PiMcpServer.current.start();
    final client = HttpClient();
    addTearDown(client.close);
    final http = await client.postUrl(
      server.urlFor(r'C:\work', sessionId: 'session-a'),
    );
    http.headers.contentType = ContentType.json;
    http.write(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': tool.name, 'arguments': <String, Object?>{}},
      }),
    );
    final response = await http.close();
    await response.drain<void>();
    expect(asked?.title, request.title);
  });

  test('maps a Pi launch id to the real conversation id for tools', () async {
    const tool = ClaudeSdkTool(
      name: 'pi_test_session',
      description: 'Returns the conversation id',
      inputSchema: {'type': 'object'},
      run: _session,
    );
    ClaudeSdkTools.register(tool);
    addTearDown(() => ClaudeSdkTools.unregister(tool.name));
    final server = await PiMcpServer.current.start();
    server.bindSession('launch-a', 'conversation-a');
    addTearDown(() => server.unbindSession('launch-a'));
    final client = HttpClient();
    addTearDown(client.close);
    final http = await client.postUrl(
      server.urlFor(r'C:\work', sessionId: 'launch-a'),
    );
    http.headers.contentType = ContentType.json;
    http.write(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': tool.name, 'arguments': <String, Object?>{}},
      }),
    );
    final response = await http.close();
    final decoded = jsonDecode(await response.transform(utf8.decoder).join());
    final content = (decoded['result'] as Map)['content'] as List;
    expect((content.single as Map)['text'], 'conversation-a');
    expect(server.sessionOf('launch-a'), 'conversation-a');
    server.unbindSession('launch-a');
    expect(server.sessionOf('launch-a'), isNull);
  });

  test('MCP listing and calls honor the bot tool gate', () async {
    const allowed = ClaudeSdkTool(
      name: 'pi_gate_allowed',
      description: 'Allowed',
      inputSchema: {'type': 'object'},
      run: _echoInput,
    );
    const blocked = ClaudeSdkTool(
      name: 'pi_gate_blocked',
      description: 'Blocked',
      inputSchema: {'type': 'object'},
      run: _echoInput,
    );
    final previousGate = ClaudeSdkTools.gate;
    ClaudeSdkTools.gate = _BotGate();
    ClaudeSdkTools.register(allowed);
    ClaudeSdkTools.register(blocked);
    addTearDown(() {
      ClaudeSdkTools.gate = previousGate;
      ClaudeSdkTools.unregister(allowed.name);
      ClaudeSdkTools.unregister(blocked.name);
    });
    final server = await PiMcpServer.current.start();
    final client = HttpClient();
    addTearDown(client.close);
    Future<Map<String, Object?>> rpc(
      String method,
      Map<String, Object?> params,
    ) async {
      final request = await client.postUrl(server.urlFor('/bot'));
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': method,
          'params': params,
        }),
      );
      final response = await request.close();
      return (jsonDecode(await response.transform(utf8.decoder).join()) as Map)
          .cast<String, Object?>();
    }

    final listed = await rpc('tools/list', const {});
    final names = ((listed['result'] as Map)['tools'] as List).map(
      (tool) => (tool as Map)['name'],
    );
    expect(names, contains(allowed.name));
    expect(names, isNot(contains(blocked.name)));
    final denied = await rpc('tools/call', {
      'name': blocked.name,
      'arguments': <String, Object?>{},
    });
    expect((denied['result'] as Map)['isError'], isTrue);
  });

  test('exposes BaoCode tools to Pi over MCP HTTP', () async {
    const tool = ClaudeSdkTool(
      name: 'pi_test_echo',
      description: 'Echoes its input',
      inputSchema: {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'},
        },
      },
      run: _echo,
    );
    ClaudeSdkTools.register(tool);
    addTearDown(() => ClaudeSdkTools.unregister(tool.name));

    final server = await PiMcpServer.current.start();
    final client = HttpClient();
    addTearDown(client.close);

    Future<Map<String, Object?>> rpc(
      String method,
      Map<String, Object?> params,
    ) async {
      final request = await client.postUrl(server.urlFor(r'C:\work'));
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': method,
          'params': params,
        }),
      );
      final response = await request.close();
      expect(response.statusCode, HttpStatus.ok);
      return (jsonDecode(await response.transform(utf8.decoder).join()) as Map)
          .cast<String, Object?>();
    }

    final initialized = await rpc('initialize', {
      'protocolVersion': '2024-11-05',
    });
    expect(
      (initialized['result'] as Map)['serverInfo'],
      containsPair('name', 'baocode'),
    );

    final listed = await rpc('tools/list', const {});
    final tools = (listed['result'] as Map)['tools'] as List;
    expect(
      tools.map((tool) => (tool as Map)['name']),
      contains('pi_test_echo'),
    );

    final called = await rpc('tools/call', {
      'name': 'pi_test_echo',
      'arguments': {'text': 'hello'},
    });
    expect(((called['result'] as Map)['content'] as List).single, {
      'type': 'text',
      'text': 'hello',
    });
  });
}

class _BotGate implements ClaudeSdkGate {
  @override
  bool offersTool(String cwd, String tool) => tool == 'pi_gate_allowed';

  @override
  bool loadsTool(String cwd, String tool) => false;

  @override
  bool tellsFeature(String cwd, String feature) => false;

  @override
  bool asksUser(String cwd) => false;
}

Future<Object> _echoInput(
  Map<String, Object?> input,
  ClaudeSdkCall call,
) async => '${input['text']}';

Future<Object> _approve(Map<String, Object?> input, ClaudeSdkCall call) async {
  final decision = await call.ask?.call(
    const ApprovalRequest(
      id: 'original',
      title: 'Allow probe?',
      toolName: 'probe',
      preview: TextPreview('probe'),
    ),
  );
  return '${decision?.name}';
}

Future<Object> _echo(Map<String, Object?> input, ClaudeSdkCall call) async =>
    '${input['text']}';

Future<Object> _session(Map<String, Object?> input, ClaudeSdkCall call) async =>
    '${call.sessionId}';
