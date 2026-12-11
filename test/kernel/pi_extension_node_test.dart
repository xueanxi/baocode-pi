import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/pi/pi_permission_extension.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  var nodeAvailable = false;
  setUpAll(() async {
    try {
      final result = await Process.run('node', ['--version']);
      nodeAvailable = result.exitCode == 0;
    } on Object {
      nodeAvailable = false;
    }
  });

  test('generated Pi extension loads and enforces switches in Node', () async {
    if (!nodeAvailable) {
      markTestSkipped('Node.js is required for the Pi extension smoke');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('bao-pi-extension-');
    addTearDown(() => dir.delete(recursive: true));
    final extension = File('${dir.path}/extension.ts');
    await extension.writeAsString(
      piExtensionSource(
        switches: const ExtensionSwitches(
          disabledServers: {'example'},
          disabledSkills: {'review'},
        ),
        readablePaths: [Directory.current.path],
        allowedTools: ['bash(npm run:*)'],
      ),
    );
    final script = File('${dir.path}/probe.mjs');
    await script.writeAsString(r'''
import { pathToFileURL } from "node:url";
import path from "node:path";
delete process.env.BAOCODE_PI_PERMISSION;
const handlers = {};
const starts = [];
const registrations = [];
const commands = {};
const pi = {
  on: (name, handler) => {
    if (name === "before_agent_start") starts.push(handler);
    else handlers[name] = handler;
  },
  getAllTools: () => [
    { name: "read", sourceInfo: { source: "builtin" } },
    { name: "grep", sourceInfo: { source: "builtin" } },
    { name: "find", sourceInfo: { source: "builtin" } },
    { name: "ls", sourceInfo: { source: "builtin" } },
    { name: "write", sourceInfo: { source: "builtin" } },
  ],
  registerTool: () => {},
  registerCommand: (name, options) => { commands[name] = options; },
  registerMcpServer: (name) => registrations.push(name),
};
const mod = await import(pathToFileURL(process.argv[2]).href);
await mod.default(pi);
process.env.BAOCODE_PI_PERMISSION = "full-access";
const denied = await handlers.tool_call(
  { toolName: "mcp__example__search", input: {}, toolCallId: "1" },
  { cwd: process.cwd() },
);
process.env.BAOCODE_PI_PERMISSION = "read-only";
const write = await handlers.tool_call(
  { toolName: "write", input: { path: "x" }, toolCallId: "2" },
  { cwd: process.cwd() },
);
const read = await handlers.tool_call(
  { toolName: "read", input: { path: process.cwd() }, toolCallId: "3" },
  { cwd: process.cwd() },
);
const outside = await handlers.tool_call(
  { toolName: "read", input: { path: path.resolve("..") }, toolCallId: "6" },
  { cwd: process.cwd() },
);
process.env.BAOCODE_PI_PERMISSION = "supervised";
let confirmations = 0;
const context = {
  cwd: process.cwd(),
  ui: { confirm: async () => { confirmations++; return true; } },
};
process.env.BAOCODE_PI_PERMISSION = "accept-edits";
const newFile = await handlers.tool_call(
  { toolName: "write", input: { path: "bao-new-file.txt" }, toolCallId: "7" },
  context,
);
const outsideNewFile = await handlers.tool_call(
  { toolName: "write", input: { path: path.resolve("..", "bao-new-file.txt") }, toolCallId: "8" },
  context,
);
process.env.BAOCODE_PI_PERMISSION = "supervised";
const commandEvent = { toolName: "bash", input: { command: "npm publish" }, toolCallId: "4" };
await handlers.tool_call(commandEvent, context);
await handlers.tool_call({ ...commandEvent, toolCallId: "5" }, context);
const beforeAllowedBuild = confirmations;
const allowedBuild = await handlers.tool_call({ ...commandEvent, toolCallId: "9", input: { command: "npm run build" } }, context);
const notifications = [];
const input = handlers.input(
  { text: "/review", source: "interactive" },
  { ui: { notify: (message, type) => notifications.push({ message, type }) } },
);
const startEvent = {
  systemPrompt: '<available_skills><skill><name>review</name><description>off</description></skill><skill><name>keep</name><description>on</description></skill></available_skills>',
};
const firstStart = await starts[0](startEvent);
const prompt = await starts[1]({
  ...startEvent,
  systemPrompt: firstStart?.systemPrompt ?? startEvent.systemPrompt,
});
const navigated = [];
await commands.baocode_rewind.handler('u1', {
  sessionManager: {
    getEntry: (id) => id === 'u1'
      ? { type: 'message', message: { role: 'user' } }
      : undefined,
  },
  navigateTree: async (id) => { navigated.push(id); },
});
await commands.baocode_rewind.handler('missing', {
  sessionManager: { getEntry: () => undefined },
  navigateTree: async (id) => { navigated.push(id); },
});
console.log(JSON.stringify({ denied, write, read, outside, confirmations, input, notifications, prompt, navigated, newFile, outsideNewFile, allowedBuild, buildConfirmations: confirmations - beforeAllowedBuild }));
''');
    final result = await Process.run('node', [
      '--experimental-strip-types',
      script.path,
      extension.path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final decoded = jsonDecode('${result.stdout}') as Map<String, dynamic>;
    expect(
      '${decoded['denied']}',
      contains('block'),
      reason: '${result.stdout}\n${result.stderr}',
    );
    expect('${decoded['denied']}', contains('switched off'));
    expect('${decoded['write']}', contains('read-only'));
    expect('${decoded['read']}', isNot(contains('block')));
    expect('${decoded['outside']}', contains('outside the folders'));
    expect(
      decoded['buildConfirmations'],
      0,
      reason: '${result.stdout}\n${result.stderr}',
    );
    expect(decoded['confirmations'], 3);
    expect('${decoded['input']}', contains('handled'));
    expect(decoded['notifications'], [
      {
        'message': 'Skill /review is switched off in BaoCode.',
        'type': 'warning',
      },
    ]);
    expect('${decoded['prompt']}', isNot(contains('<name>review</name>')));
    expect('${decoded['prompt']}', contains('<name>keep</name>'));
    expect(decoded['navigated'], ['u1']);
    expect(decoded['newFile'], isNull);
    expect(decoded['outsideNewFile'], isNull);
  });
}
