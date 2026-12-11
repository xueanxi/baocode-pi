import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'remote_harness.dart';

void main() {
  late RemoteHarness remote;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('baocode-remote-pi-');
    remote = await RemoteHarness.start(piSessionRoot: dir.path);
  });

  tearDown(() async {
    await remote.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('starts Pi over RPC and reads its native session catalog', () async {
    final script = File(p.join(dir.path, 'fake-pi.js'));
    await script.writeAsString(r'''
const readline = require('node:readline');
const rl = readline.createInterface({ input: process.stdin });
rl.on('line', (line) => {
  const command = JSON.parse(line);
  const data = command.type === 'get_state'
    ? { sessionId: 's1', sessionFile: 'session.jsonl', model: { provider: 'mock', id: 'model' }, thinkingLevel: 'off', isStreaming: false }
    : command.type === 'get_available_models'
      ? { models: [{ provider: 'mock', id: 'model', name: 'Model', contextWindow: 1000 }] }
      : {};
  process.stdout.write(JSON.stringify({ id: command.id, type: 'response', command: command.type, success: true, data }) + '\n');
});
''');
    final File launcher;
    if (Platform.isWindows) {
      launcher = File(p.join(dir.path, 'pi.cmd'));
      await launcher.writeAsString('@echo off\r\nnode "%~dp0fake-pi.js"\r\n');
    } else {
      launcher = File(p.join(dir.path, 'pi'));
      await launcher.writeAsString(
        '#!/bin/sh\n'
        'exec node "\$(dirname "\$0")/fake-pi.js"\n',
      );
      await Process.run('chmod', ['755', launcher.path]);
    }

    final process = await remote.client.piStart(
      cwd: dir.path,
      arguments: const ['--mode', 'rpc'],
      extension: 'export default () => {};',
      environment: {'BAOCODE_PI_PATH': launcher.path},
    );
    final lines = StreamIterator(
      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .map((line) => jsonDecode(line) as Map<String, Object?>),
    );
    final pending = lines.moveNext();
    process.write(utf8.encode('{"id":"1","type":"get_state"}\n'));
    expect(await pending, isTrue);
    expect(lines.current['command'], 'get_state');
    expect((lines.current['data'] as Map)['sessionId'], 's1');
    await lines.cancel();
    process.kill(force: true);
    await process.exitCode;

    final session = File(p.join(dir.path, 'session.jsonl'));
    await session.writeAsString(
      [
        jsonEncode({
          'type': 'session',
          'id': 's1',
          'cwd': dir.path,
          'timestamp': '2026-01-01T00:00:00Z',
        }),
        jsonEncode({
          'type': 'message',
          'id': 'm1',
          'timestamp': '2026-01-01T00:00:01Z',
          'message': {'role': 'user', 'content': 'Hello remote Pi'},
        }),
      ].join('\n'),
    );
    final projects = await remote.client.piProjects();
    expect(projects.single['path'], dir.path);
    expect(
      (await remote.client.piRead(session.path)).last['message'],
      isA<Map>(),
    );
    await remote.client.piDelete('s1');
    expect(await session.exists(), isFalse);
  });
}
