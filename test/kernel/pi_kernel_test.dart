import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_auxiliary_setting.dart';
import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/pi/pi_history.dart';
import 'package:baocode/kernel/pi/pi_kernel.dart';
import 'package:baocode/kernel/pi/pi_mcp_server.dart';
import 'package:baocode/kernel/pi/pi_session_catalog_io.dart';
import 'package:baocode/kernel/pi/pi_transport.dart';
import 'package:baocode/kernel/queued_messages.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

const _descriptor = KernelDescriptor(
  id: 'pi',
  label: 'Pi',
  icon: Icons.data_object_rounded,
  description: 'Pi',
  create: _unused,
  localOnly: true,
);

PiKernel _unused(KernelContext context) =>
    throw UnsupportedError('constructed by each test');

void main() {
  late _FakePi server;
  late PiKernel kernel;
  late List<KernelEvent> events;
  late List<PiLaunch> launches;

  setUp(() {
    server = _FakePi();
    launches = [];
    events = [];
    kernel = PiKernel(
      _descriptor,
      const KernelContext(cwd: '/project'),
      start: (launch) async {
        launches.add(launch);
        return server;
      },
    );
    kernel.events.listen(events.add);
  });

  tearDown(() => kernel.dispose());

  Future<void> ready() async {
    kernel.prepare();
    await pumpEventQueue();
    expect(kernel.health.status, KernelHealthStatus.ready);
  }

  testWidgets('a sent Pi message opens in place when clicked', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'pi',
      label: 'Pi',
      icon: Icons.data_object_rounded,
      description: 'Pi',
      create: (context) =>
          PiKernel(descriptor, context, start: (_) async => server),
    );
    final session = ChatSession(
      kernel: descriptor,
      kernels: [descriptor],
      historyCount: 0,
    );
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: ChatScreen(session: session),
      ),
    );
    await tester.pump();
    server.promptDisposition = 'started';
    session.send(const ComposerMessage(text: 'Hello Pi'));
    await tester.pump(const Duration(milliseconds: 100));
    server.emit({'type': 'agent_settled'});
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(
      find.ancestor(
        of: find.descendant(
          of: find.byType(SuperListView),
          matching: find.text('Hello Pi'),
        ),
        matching: find.byType(UserMessageBubble),
      ),
    );
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byType(MarkdownEditor),
      ),
      findsOneWidget,
    );
    final editor = tester.widget<MarkdownEditor>(
      find.descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byType(MarkdownEditor),
      ),
    );
    final controller = editor.controller as ComposerController;
    controller.replace(0, controller.length, 'Edited Pi');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));

    final prompts = server.written
        .where((message) => message['type'] == 'prompt')
        .map((message) => message['message'])
        .toList();
    expect(prompts, hasLength(3));
    expect(prompts[0], 'Hello Pi');
    expect(prompts[1], '/baocode_rewind pi-user-1');
    expect(prompts[2], startsWith('Edited Pi'));
    expect((session.itemAt(0) as UserMessageItem).text, 'Edited Pi');
    server.emit({'type': 'agent_settled'});
    await tester.pump(const Duration(milliseconds: 100));
  });

  test('rewinds Pi before a sent message and can rewind again', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'first'));
    await pumpEventQueue();
    server.emit({'type': 'agent_settled'});
    kernel.send(const KernelTurn(id: 't2', text: 'second'));
    await pumpEventQueue();
    server.emit({'type': 'agent_settled'});
    await pumpEventQueue();

    expect(await kernel.rewind(itemId: 't2', index: 1, turns: 1), isTrue);
    expect(
      server.written.singleWhere(
        (message) =>
            message['type'] == 'prompt' &&
            message['message'] == '/baocode_rewind pi-user-2',
      ),
      isNotNull,
    );
    expect(events.whereType<Rewound>().single.itemId, 't2');

    kernel.send(const KernelTurn(id: 't3', text: 'replacement'));
    await pumpEventQueue();
    server.emit({'type': 'agent_settled'});
    await pumpEventQueue();
    expect(await kernel.rewind(itemId: 't1', index: 0, turns: 2), isTrue);
    expect(
      server.written.where(
        (message) =>
            message['type'] == 'prompt' &&
            message['message'] == '/baocode_rewind pi-user-1',
      ),
      hasLength(1),
    );
  });

  test('a rejected Pi rewind leaves the conversation in place', () async {
    await ready();
    server.rejectRewind = true;
    kernel.send(const KernelTurn(id: 't1', text: 'first'));
    await pumpEventQueue();
    server.emit({'type': 'agent_settled'});
    await pumpEventQueue();

    expect(await kernel.rewind(itemId: 't1', index: 0, turns: 1), isFalse);
    expect(events.whereType<Rewound>(), isEmpty);
    expect(
      events.whereType<ItemUpserted>().map((event) => event.item),
      contains(
        isA<NoticeItem>().having(
          (notice) => notice.text,
          'text',
          contains('Could not rewind Pi conversation'),
        ),
      ),
    );
  });

  test('binds the MCP launch id to Pi real session id', () async {
    await ready();
    expect(
      PiMcpServer.current.sessionOf(launches.single.mcpSession),
      kernel.sessionId,
    );
  });

  test('renders BaoCode MCP tools with their kind and summary', () async {
    final tool = ClaudeSdkTool(
      name: 'pi_render_probe',
      description: 'Probe',
      inputSchema: {'type': 'object'},
      kind: ToolKind.browser,
      summary: (input, output) => 'Example page',
      run: _unusedSdkTool,
    );
    ClaudeSdkTools.register(tool);
    addTearDown(() => ClaudeSdkTools.unregister(tool.name));
    await ready();
    server.emit({
      'type': 'tool_execution_start',
      'toolCallId': 'sdk-1',
      'toolName': 'mcp__baocode__pi_render_probe',
      'args': <String, Object?>{},
    });
    final item = events.whereType<ItemUpserted>().last.item;
    expect(item, isA<ToolCallItem>());
    expect((item as ToolCallItem).kind, ToolKind.browser);
    expect(item.target, 'Example page');
  });

  test('disabled Pi skills are absent from the command list', () async {
    final previous = ExtensionSwitches.current;
    ExtensionSwitches.current = () =>
        const ExtensionSwitches(disabledSkills: {'review'});
    addTearDown(() => ExtensionSwitches.current = previous);
    await ready();
    expect(kernel.commands.map((command) => command.name), [
      'compact',
      'skill:pdf',
    ]);
  });

  test('passes extension switches to the Pi process at launch', () async {
    final previous = ExtensionSwitches.current;
    ExtensionSwitches.current = () => const ExtensionSwitches(
      disabledServers: {'example'},
      disabledTools: {
        'baocode': {'browser'},
      },
      disabledSkills: {'review'},
    );
    addTearDown(() => ExtensionSwitches.current = previous);
    await ready();
    expect(launches.single.switches.disabledServers, {'example'});
    expect(launches.single.switches.disabledSkills, {'review'});
    expect(launches.single.switches.toolEnabled('baocode', 'browser'), isFalse);
  });

  test('passes the current KernelWorkspace policy to Pi', () async {
    kernel.dispose();
    kernel = PiKernel(
      _descriptor,
      KernelContext(
        cwd: '/project',
        workspace: () => const KernelWorkspace(
          folders: ['/project/one'],
          reaches: ['/shared'],
          instructions: 'Follow the workspace rules.',
          ownPrompt: true,
          tools: ['Read', 'Bash'],
          userServers: true,
          allowedTools: ['Read'],
          approvesAll: true,
        ),
      ),
      start: (launch) async {
        launches.add(launch);
        return server;
      },
    );
    kernel.events.listen(events.add);

    await ready();

    final launch = launches.single;
    expect(launch.additionalDirectories, ['/project/one', '/shared']);
    expect(launch.instructions, 'Follow the workspace rules.');
    expect(launch.ownPrompt, isTrue);
    expect(launch.tools, ['Read', 'Bash']);
    expect(launch.userServers, isTrue);
    expect(launch.allowedTools, ['Read']);
    expect(launch.approvesAll, isTrue);
  });

  test(
    'steers messages during a turn when the workspace requires it',
    () async {
      kernel.dispose();
      kernel = PiKernel(
        _descriptor,
        KernelContext(
          cwd: '/project',
          workspace: () => const KernelWorkspace(
            folders: [],
            queuedMessages: QueuedMessages.duringTurn,
          ),
        ),
        start: (launch) async {
          launches.add(launch);
          return server;
        },
      );
      kernel.events.listen(events.add);
      await ready();

      kernel.send(const KernelTurn(id: 't1', text: 'first'));
      await pumpEventQueue();
      kernel.send(const KernelTurn(id: 't2', text: 'while working'));
      await pumpEventQueue();

      final prompts = server.written
          .where((m) => m['type'] == 'prompt')
          .toList();
      expect(prompts, hasLength(2));
      expect(prompts.last['message'], 'while working');
      expect(prompts.last['streamingBehavior'], 'steer');
      expect(
        events
            .whereType<ItemUpserted>()
            .singleWhere((event) => event.id == 't2')
            .item,
        isA<UserMessageItem>().having((item) => item.queued, 'queued', isFalse),
      );

      server.emit({'type': 'agent_settled'});
      await pumpEventQueue();
    },
  );

  test('restarts an idle Pi session when extension switches change', () async {
    kernel.dispose();
    final changes = ValueNotifier(0);
    final previousChanges = ExtensionSwitches.changes;
    final previousCurrent = ExtensionSwitches.current;
    var switches = ExtensionSwitches.none;
    ExtensionSwitches.changes = changes;
    ExtensionSwitches.current = () => switches;
    addTearDown(() {
      ExtensionSwitches.changes = previousChanges;
      ExtensionSwitches.current = previousCurrent;
      changes.dispose();
    });
    final restartedLaunches = <PiLaunch>[];
    final servers = <_FakePi>[];
    final restarted = PiKernel(
      _descriptor,
      const KernelContext(cwd: '/project'),
      start: (launch) async {
        restartedLaunches.add(launch);
        final transport = _FakePi();
        servers.add(transport);
        return transport;
      },
    );
    addTearDown(restarted.dispose);
    restarted.prepare();
    await pumpEventQueue();
    switches = const ExtensionSwitches(disabledServers: {'example'});
    changes.value++;
    await pumpEventQueue();
    expect(restartedLaunches, hasLength(2));
    expect(
      restartedLaunches.last.mcpSession,
      isNot(restartedLaunches.first.mcpSession),
    );
    expect(restartedLaunches.last.switches.disabledServers, {'example'});
  });

  test('answers MCP tool approval requests in the Pi conversation', () async {
    await ready();
    final decision = launches.single.onMcpAsk!(
      const ApprovalRequest(
        id: 'mcp-approval',
        title: 'Allow probe?',
        toolName: 'probe',
        preview: TextPreview('probe'),
      ),
    );
    final request = events.whereType<InteractionRequested>().single;
    expect(request.request.id, startsWith('pi-sdk:'));
    kernel.answer(
      request.request.id,
      const ApprovalAnswer(ApprovalDecision.allowAlways),
    );
    expect(await decision, ApprovalDecision.allowAlways);
    final before = events.whereType<InteractionRequested>().length;
    expect(
      await launches.single.onMcpAsk!(
        const ApprovalRequest(
          id: 'mcp-approval-again',
          title: 'Allow probe?',
          toolName: 'probe',
          preview: TextPreview('probe'),
        ),
      ),
      ApprovalDecision.allowAlways,
    );
    expect(events.whereType<InteractionRequested>(), hasLength(before));
  });

  test('reports a BaoCode model that Pi does not offer', () async {
    kernel.dispose();
    events.clear();
    final other = PiKernel(
      _descriptor,
      KernelContext(
        cwd: '/project',
        settings: {KernelChoiceKind.model.name: 'upstream/model'},
      ),
      start: (_) async => server,
    );
    addTearDown(other.dispose);
    other.events.listen(events.add);
    other.prepare();
    await pumpEventQueue();
    expect(
      events.whereType<ItemUpserted>().map((event) => event.item),
      contains(
        isA<NoticeItem>().having(
          (notice) => notice.text,
          'text',
          contains('upstream/model'),
        ),
      ),
    );
  });

  test('rechecks switches changed while Pi was starting', () async {
    kernel.dispose();
    final changes = ValueNotifier(0);
    final previousChanges = ExtensionSwitches.changes;
    final previousCurrent = ExtensionSwitches.current;
    var switches = ExtensionSwitches.none;
    ExtensionSwitches.changes = changes;
    ExtensionSwitches.current = () => switches;
    addTearDown(() {
      ExtensionSwitches.changes = previousChanges;
      ExtensionSwitches.current = previousCurrent;
      changes.dispose();
    });
    final servers = <_FakePi>[];
    final starting = PiKernel(
      _descriptor,
      const KernelContext(cwd: '/project'),
      start: (_) async {
        final transport = servers.isEmpty ? _SlowPi() : _FakePi();
        servers.add(transport);
        return transport;
      },
    );
    addTearDown(starting.dispose);
    starting.prepare();
    await Future<void>.delayed(const Duration(milliseconds: 1));
    switches = const ExtensionSwitches(disabledServers: {'example'});
    changes.value++;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await pumpEventQueue();
    expect(servers, hasLength(2));
    expect(starting.health.status, KernelHealthStatus.ready);
    starting.send(const KernelTurn(id: 'after-start', text: 'hello'));
    await pumpEventQueue();
    expect(
      servers.last.written.where((message) => message['type'] == 'prompt'),
      hasLength(1),
    );
  });

  test('rechecks switches changed during a restart', () async {
    kernel.dispose();
    final changes = ValueNotifier(0);
    final previousChanges = ExtensionSwitches.changes;
    final previousCurrent = ExtensionSwitches.current;
    var switches = ExtensionSwitches.none;
    ExtensionSwitches.changes = changes;
    ExtensionSwitches.current = () => switches;
    addTearDown(() {
      ExtensionSwitches.changes = previousChanges;
      ExtensionSwitches.current = previousCurrent;
      changes.dispose();
    });
    final servers = <_FakePi>[];
    final restarting = PiKernel(
      _descriptor,
      const KernelContext(cwd: '/project'),
      start: (_) async {
        final transport = _SlowPi();
        servers.add(transport);
        return transport;
      },
    );
    addTearDown(restarting.dispose);
    restarting.prepare();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await pumpEventQueue();
    switches = const ExtensionSwitches(disabledServers: {'one'});
    changes.value++;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    switches = const ExtensionSwitches(disabledServers: {'one', 'two'});
    changes.value++;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await pumpEventQueue();
    expect(servers.length, greaterThanOrEqualTo(3));
    expect(restarting.health.status, KernelHealthStatus.ready);
    restarting.send(const KernelTurn(id: 'after-restart', text: 'hello'));
    await pumpEventQueue();
    expect(
      servers.last.written.where((message) => message['type'] == 'prompt'),
      hasLength(1),
    );
  });

  test('Pi is registered beside the existing kernels', () {
    expect(KernelRegistry.pi.id, 'pi');
    expect(KernelRegistry.pi.localOnly, isFalse);
    expect(KernelRegistry.all.map((kernel) => kernel.id), contains('pi'));
  });

  test(
    'discovers native models and streams a prompt, tools and usage',
    () async {
      await ready();
      expect(kernel.model.options.first.id, 'mock/model');
      expect(kernel.contextWindow, 200000);
      expect(
        kernel.commands.map((command) => command.name),
        containsAll(['compact', 'skill:pdf']),
      );

      kernel.send(
        const KernelTurn(id: 't1', text: 'inspect this', notes: ['a note']),
      );
      await pumpEventQueue();
      final prompt = server.written.singleWhere((m) => m['type'] == 'prompt');
      expect(prompt['message'], 'inspect this\n\na note');
      expect(
        server.written.singleWhere((m) => m['type'] == 'get_available_models'),
        isNotNull,
      );

      final previousLedger = UsageLedger.current;
      final ledger = UsageLedger.current = UsageLedger(MemoryUsageStorage());
      addTearDown(() {
        ledger.dispose();
        UsageLedger.current = previousLedger;
      });
      server.emit({
        'type': 'message_start',
        'message': {
          'role': 'assistant',
          'provider': 'mock',
          'model': 'model',
          'content': [],
          'usage': {'input': 10, 'output': 0, 'totalTokens': 10},
        },
      });
      expect(ledger.underway('session-1'), hasLength(1));

      server.emit({
        'type': 'message_update',
        'message': {'role': 'assistant', 'content': []},
        'assistantMessageEvent': {'type': 'text_start', 'contentIndex': 0},
      });
      server.emit({
        'type': 'message_update',
        'message': {'role': 'assistant', 'content': []},
        'assistantMessageEvent': {
          'type': 'text_delta',
          'contentIndex': 0,
          'delta': 'Hello',
        },
      });
      server.emit({
        'type': 'message_update',
        'message': {'role': 'assistant', 'content': []},
        'assistantMessageEvent': {
          'type': 'text_end',
          'contentIndex': 0,
          'content': 'Hello',
        },
      });
      server.emit({
        'type': 'tool_execution_start',
        'toolCallId': 'call-1',
        'toolName': 'read',
        'args': {'path': 'lib/main.dart'},
      });
      server.emit({
        'type': 'tool_execution_end',
        'toolCallId': 'call-1',
        'toolName': 'read',
        'args': {'path': 'lib/main.dart'},
        'result': {
          'content': [
            {'type': 'text', 'text': 'file contents'},
          ],
        },
        'isError': false,
      });
      server.emit({
        'type': 'message_end',
        'message': {
          'role': 'assistant',
          'content': [],
          'stopReason': 'stop',
          'usage': {
            'input': 10,
            'output': 5,
            'totalTokens': 15,
            'cost': {'total': 0.01},
          },
        },
      });
      server.emit({'type': 'agent_settled'});

      expect(events.whereType<TextDelta>().single.text, 'Hello');
      final completed = events.whereType<ItemCompleted>().firstWhere(
        (event) => event.item is AssistantTextItem,
      );
      expect((completed.item! as AssistantTextItem).raw, 'Hello');
      final tool =
          events
                  .whereType<ItemUpserted>()
                  .lastWhere((event) => event.id == 'call-1')
                  .item
              as ToolCallItem;
      expect(tool.kind, ToolKind.read);
      expect(tool.output, 'file contents');
      expect(events.whereType<UsageReported>().single.usage.used, 15);
      final ended = events.whereType<TurnEnded>().single;
      expect(ended.usage?.inputTokens, 10);
      expect(ended.usage?.costUsd, 0.01);

      ledger.flush();
      final calls = await ledger.ofSession('session-1');
      expect(calls, hasLength(1));
      final call = calls.single;
      expect((call.provider, call.model), ('mock', 'model'));
      expect((call.input, call.output, call.total), (10, 5, 15));
      expect(call.reportedCostUsd, 0.01);
      expect(ledger.hasCalls('session-1'), isTrue);
      expect(ledger.underway('session-1'), isEmpty);
      final summary = UsageSummary.of(calls, const UsageFilter());
      expect(summary.totals.total, 15);
      expect(summary.totals.cost.byCurrency['USD'], closeTo(0.01, 1e-9));
      expect(summary.totals.cost.unpriced, 0);
    },
  );

  test('streams Pi 1.4 RPC text events without cumulative messages', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'introduce this'));
    await pumpEventQueue();

    server.emit({
      'type': 'message_update',
      'usage': {'input': 10, 'output': 1, 'totalTokens': 11},
      'assistantMessageEvent': {'type': 'text_start', 'contentIndex': 0},
    });
    server.emit({
      'type': 'message_update',
      'usage': {'input': 10, 'output': 2, 'totalTokens': 12},
      'assistantMessageEvent': {
        'type': 'text_delta',
        'contentIndex': 0,
        'delta': 'Hello',
      },
    });
    server.emit({
      'type': 'message_update',
      'usage': {'input': 10, 'output': 3, 'totalTokens': 13},
      'assistantMessageEvent': {
        'type': 'text_end',
        'contentIndex': 0,
        'content': 'Hello',
      },
    });
    server.emit({
      'type': 'message_end',
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Hello'},
        ],
        'stopReason': 'stop',
        'usage': {'input': 10, 'output': 3, 'totalTokens': 13},
      },
    });
    server.emit({'type': 'agent_settled'});

    expect(events.whereType<TextDelta>().single.text, 'Hello');
    final completed = events.whereType<ItemCompleted>().singleWhere(
      (event) => event.item is AssistantTextItem,
    );
    expect((completed.item! as AssistantTextItem).raw, 'Hello');
    expect(events.whereType<UsageReported>().last.usage.used, 13);
    expect(events.whereType<TurnEnded>().single.interrupted, isFalse);
  });

  test('records each Pi model request in the session usage ledger', () async {
    final previous = UsageLedger.current;
    final ledger = UsageLedger.current = UsageLedger(MemoryUsageStorage());
    addTearDown(() => UsageLedger.current = previous);
    await ready();

    kernel.send(const KernelTurn(id: 'usage-turn', text: 'Count this'));
    await pumpEventQueue();
    server.emit({
      'type': 'message_start',
      'message': {'role': 'assistant'},
    });
    server.emit({
      'type': 'message_end',
      'message': {
        'role': 'assistant',
        'provider': 'openai',
        'model': 'gpt-test',
        'stopReason': 'stop',
        'usage': {
          'input': 100,
          'output': 20,
          'cacheRead': 30,
          'cacheWrite': 10,
          'totalTokens': 160,
          'cost': {'total': 0.25},
        },
      },
    });
    server.emit({'type': 'agent_settled'});
    await pumpEventQueue();

    final calls = await ledger.ofSession('session-1');
    expect(calls, hasLength(1));
    expect(calls.single.model, 'gpt-test');
    expect(calls.single.prompt, 140);
    expect(calls.single.output, 20);
    expect(calls.single.promptId, 'usage-turn');
    final stats = events.whereType<StatsReported>().last.stats;
    expect(stats.costUsd, 0.25);
    expect(kernel, isA<ReportsUsage>());
  });

  test('tracks Pi background tasks, streams output and stops them', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'start a server'));
    await pumpEventQueue();
    server.emit({
      'type': 'tool_execution_end',
      'toolCallId': 'bg-1',
      'toolName': 'baocode_background_bash',
      'args': {'command': 'flutter run'},
      'result': {
        'content': const [],
        'details': {
          'baocodeBackgroundTask': {
            'id': 'task-1',
            'command': 'flutter run',
            'outputFile': '/tmp/task/output.log',
            'exitFile': '/tmp/task/exit-code',
            'stopFile': '/tmp/task/stop',
            'pid': 42,
          },
        },
      },
      'isError': false,
    });
    expect(kernel, isA<RunsBackgroundTasks>());
    final task = events.whereType<TasksReported>().last.tasks.single;
    expect(task.id, 'task-1');
    expect(task.background, isTrue);
    expect(task.status, CommandStatus.running);

    kernel.stopTask('task-1');
    await pumpEventQueue();
    expect(server.files['/tmp/task/stop'], 'stop');

    server.files['/tmp/task/output.log'] = 'server ready\n';
    server.files['/tmp/task/exit-code'] = '0';
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await pumpEventQueue();
    expect(
      events.whereType<TasksReported>().last.tasks.single.status,
      CommandStatus.succeeded,
    );
    final terminal =
        events
                .whereType<ItemUpserted>()
                .lastWhere((event) => event.id == 'bg-1')
                .item
            as TerminalItem;
    expect(terminal.background, isTrue);
    expect(terminal.output, 'server ready\n');
    expect(terminal.status, CommandStatus.succeeded);
  });

  test('tracks Pi subagents as agent tasks in the task panel', () async {
    await ready();
    kernel.send(const KernelTurn(id: 'agent-turn', text: 'Delegate this'));
    await pumpEventQueue();
    server.emit({
      'type': 'tool_execution_start',
      'toolCallId': 'subagent-1',
      'toolName': 'subagent',
      'args': {'agent': 'scout', 'task': 'Find the authentication code'},
    });

    var task = events.whereType<TasksReported>().last.tasks.single;
    expect(task.kind, KernelTaskKind.agent);
    expect(task.status, CommandStatus.running);
    expect(task.description, 'Find the authentication code');
    expect(task.stoppable, isFalse);
    final card = events.whereType<ItemUpserted>().last.item as ToolCallItem;
    expect(card.kind, ToolKind.agent);

    kernel.moveToBackground('subagent-1');
    task = events.whereType<TasksReported>().last.tasks.single;
    expect(task.background, isTrue);

    server.emit({
      'type': 'tool_execution_end',
      'toolCallId': 'subagent-1',
      'toolName': 'subagent',
      'result': {
        'content': [
          {'type': 'text', 'text': 'Found auth.dart'},
        ],
      },
      'isError': false,
    });
    task = events.whereType<TasksReported>().last.tasks.single;
    expect(task.status, CommandStatus.succeeded);
    expect(task.summary, 'Found auth.dart');
  });

  test('marks background tasks failed when Pi exits', () async {
    await ready();
    server.emit({
      'type': 'tool_execution_end',
      'toolCallId': 'bg-1',
      'toolName': 'baocode_background_bash',
      'args': {'command': 'watch'},
      'result': {
        'content': const [],
        'details': {
          'baocodeBackgroundTask': {
            'id': 'task-1',
            'command': 'watch',
            'outputFile': '/tmp/task/output.log',
            'exitFile': '/tmp/task/exit-code',
            'stopFile': '/tmp/task/stop',
            'pid': 42,
          },
        },
      },
      'isError': false,
    });
    server.close();
    await pumpEventQueue();
    final task = events.whereType<TasksReported>().last.tasks.single;
    expect(task.status, CommandStatus.failed);
    expect(task.summary, 'Pi stopped');
    expect(task.stoppable, isFalse);
  });

  test('reports Pi edit patches for diff review and undo', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'edit it'));
    await pumpEventQueue();
    const patch =
        '--- lib/a.dart\n+++ lib/a.dart\n@@ -1,2 +1,2 @@\n keep\n-old\n+new\n';
    server.emit({
      'type': 'tool_execution_start',
      'toolCallId': 'edit-1',
      'toolName': 'edit',
      'args': {
        'path': 'lib/a.dart',
        'edits': [
          {'oldText': 'old', 'newText': 'new'},
        ],
      },
    });
    server.emit({
      'type': 'tool_execution_end',
      'toolCallId': 'edit-1',
      'toolName': 'edit',
      'args': {
        'path': 'lib/a.dart',
        'edits': [
          {'oldText': 'old', 'newText': 'new'},
        ],
      },
      'result': {
        'content': const [],
        'details': {'patch': patch},
      },
      'isError': false,
    });
    final edited = events.whereType<FileEdited>().single;
    expect(edited.turnId, 't1');
    expect(edited.change.path, 'lib/a.dart');
    expect((edited.change.added, edited.change.removed), (1, 1));
    expect((edited.original! as OriginalByPatch).diff, patch);
    final card =
        events
                .whereType<ItemUpserted>()
                .lastWhere((event) => event.id == 'edit-1:diff')
                .item
            as CodeDiffItem;
    expect(card.added, 1);
    expect(card.removed, 1);
  });

  test(
    'reports new and overwritten Pi writes with their original text',
    () async {
      await ready();
      kernel.send(const KernelTurn(id: 't1', text: 'write it'));
      await pumpEventQueue();
      server.emit({
        'type': 'tool_execution_end',
        'toolCallId': 'write-1',
        'toolName': 'write',
        'args': {'path': 'lib/new.dart', 'content': 'new\n'},
        'result': {
          'content': const [],
          'details': {
            'baocodeOriginal': {'exists': false, 'text': ''},
          },
        },
        'isError': false,
      });
      server.emit({
        'type': 'tool_execution_end',
        'toolCallId': 'write-2',
        'toolName': 'write',
        'args': {'path': 'lib/old.dart', 'content': 'after\n'},
        'result': {
          'content': const [],
          'details': {
            'baocodeOriginal': {'exists': true, 'text': 'before\n'},
          },
        },
        'isError': false,
      });
      server.emit({
        'type': 'tool_execution_end',
        'toolCallId': 'write-3',
        'toolName': 'write',
        'args': {'path': '.env', 'content': 'SECRET=value\n'},
        'result': {'content': const [], 'details': const <String, Object?>{}},
        'isError': false,
      });
      final edits = events.whereType<FileEdited>().toList();
      expect(edits.first.change.kind, FileChangeKind.added);
      expect((edits.first.original! as OriginalText).text, isNull);
      expect(edits[1].change.kind, FileChangeKind.modified);
      expect((edits[1].original! as OriginalText).text, 'before\n');
      final overwriteDiff =
          events
                  .whereType<ItemUpserted>()
                  .lastWhere((event) => event.id == 'write-2:diff')
                  .item
              as CodeDiffItem;
      expect((overwriteDiff.added, overwriteDiff.removed), (1, 1));
      expect(edits[2].change.path, '.env');
      expect(edits[2].change.tracked, isFalse);
      expect(edits[2].original, isNull);
      expect(
        events.whereType<ItemUpserted>().where(
          (event) => event.id == 'write-3:diff',
        ),
        isEmpty,
      );
    },
  );

  test('bridges Pi confirmations and remembers session approval', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'run it'));
    await pumpEventQueue();

    server.emit({
      'type': 'extension_ui_request',
      'id': 'native-1',
      'method': 'confirm',
      'title': 'Allow bash?',
      'message': '{"command":"flutter test"}',
    });
    final requests = events.whereType<InteractionRequested>().toList();
    expect(requests, hasLength(1));
    final request = requests.single.request as ApprovalRequest;
    expect((request.preview as TextPreview).text, contains('flutter test'));
    kernel.answer(
      request.id,
      const ApprovalAnswer(ApprovalDecision.allowAlways),
    );
    kernel.answer(request.id, const ApprovalAnswer(ApprovalDecision.deny));
    expect(
      server.written.where((m) => m['type'] == 'extension_ui_response').single,
      containsPair('confirmed', true),
    );

    server.emit({
      'type': 'extension_ui_request',
      'id': 'native-2',
      'method': 'confirm',
      'title': 'Allow bash?',
      'message': '{"command":"flutter test"}',
    });
    final responses = server.written
        .where((m) => m['type'] == 'extension_ui_response')
        .toList();
    expect(responses.last['id'], 'native-2');
    expect(responses.last['confirmed'], true);
    expect(events.whereType<InteractionRequested>().length, 1);
  });

  test('queues messages, cancels and reorders them', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'first'));
    await pumpEventQueue();
    kernel
      ..send(const KernelTurn(id: 't2', text: 'second'))
      ..send(const KernelTurn(id: 't3', text: 'third'));
    final user =
        events
                .whereType<ItemUpserted>()
                .lastWhere((event) => event.id == 't2')
                .item
            as UserMessageItem;
    expect(user.queued, isTrue);
    expect(await kernel.cancelQueued('t2'), isTrue);
    expect(await kernel.cancelQueued('t2'), isFalse);
    expect(events.whereType<ItemRemoved>().single.id, 't2');

    kernel.send(const KernelTurn(id: 't4', text: 'fourth'));
    kernel.moveQueued('t4', 0);
    expect(events.whereType<QueueReordered>().last.ids, ['t4', 't3']);
    server.emit({'type': 'agent_settled'});
    await pumpEventQueue();
    final prompts = server.written.where((m) => m['type'] == 'prompt').toList();
    expect(prompts.map((m) => m['message']), ['first', 'fourth']);
  });

  test('selects Pi models and thinking levels over RPC', () async {
    await ready();
    kernel.model.select('mock/other');
    kernel.effort.select('mock/other', 'high');
    await pumpEventQueue();
    expect(
      server.written.singleWhere((m) => m['type'] == 'set_model'),
      containsPair('modelId', 'other'),
    );
    expect(
      server.written.where((m) => m['type'] == 'set_thinking_level').last,
      containsPair('level', 'high'),
    );
  });

  test('restart supersedes an in-flight start without leaking it', () async {
    final first = Completer<PiTransport>();
    final firstServer = _FakePi();
    final secondServer = _FakePi();
    var starts = 0;
    kernel.dispose();
    kernel = PiKernel(
      _descriptor,
      const KernelContext(cwd: '/project'),
      start: (_) {
        starts++;
        return starts == 1 ? first.future : Future.value(secondServer);
      },
    );
    kernel.prepare();
    await pumpEventQueue();
    kernel.restart();
    await pumpEventQueue();
    first.complete(firstServer);
    await pumpEventQueue();
    expect(starts, 2);
    expect(firstServer.closed, isTrue);
    expect(kernel.health.status, KernelHealthStatus.ready);
    expect(secondServer.written.any((m) => m['type'] == 'get_state'), isTrue);
  });

  test('a handled slash command settles without agent_settled', () async {
    await ready();
    server.promptDisposition = 'handled';
    kernel.send(const KernelTurn(id: 't1', text: '/compact'));
    await pumpEventQueue();
    expect(events.whereType<TurnEnded>().single.turnId, 't1');
  });

  test('older Pi handled commands settle through an idle probe', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: '/compact'));
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await pumpEventQueue();
    expect(events.whereType<TurnEnded>().single.turnId, 't1');
  });

  test(
    'permission changes during a turn do not misreport the active mode',
    () async {
      await ready();
      kernel.send(const KernelTurn(id: 't1', text: 'run it'));
      await pumpEventQueue();
      kernel.permission.select('full-access');
      expect(kernel.permission.selected, 'supervised');
      expect(launches.single.permissionMode, PiPermissionMode.supervised);
    },
  );

  test('ignores fire-and-forget extension UI updates', () async {
    await ready();
    server.emit({
      'type': 'extension_ui_request',
      'id': 'status-1',
      'method': 'setStatus',
      'statusKey': 'work',
      'statusText': 'Working',
    });
    server.emit({
      'type': 'extension_ui_request',
      'id': 'title-1',
      'method': 'setTitle',
      'title': 'New title',
    });
    expect(events.whereType<InteractionRequested>(), isEmpty);
  });

  test('cancels a pending Pi confirmation when its turn ends', () async {
    await ready();
    kernel.send(const KernelTurn(id: 't1', text: 'run it'));
    await pumpEventQueue();
    server.emit({
      'type': 'extension_ui_request',
      'id': 'native-1',
      'method': 'confirm',
      'title': 'Allow bash?',
      'message': 'flutter test',
    });
    server.emit({'type': 'agent_settled'});
    final response = server.written.singleWhere(
      (message) => message['type'] == 'extension_ui_response',
    );
    expect(response['id'], 'native-1');
    expect(response['cancelled'], true);
    expect(
      events.whereType<InteractionResolved>().single.requestId,
      'pi-ui:native-1',
    );
  });

  test(
    'loads native history and passes the session file when resuming',
    () async {
      server = _FakePi();
      server.entries.add({
        'id': 'old',
        'type': 'message',
        'parentId': 'root',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Earlier question'},
          ],
        },
      });
      server.setLeaf('old');
      kernel.dispose();
      kernel = PiKernel(
        _descriptor,
        KernelContext(
          cwd: '/project',
          resume: SessionRecord(
            id: 'session-1',
            title: 'Earlier',
            updatedAt: DateTime(2026),
            cwd: '/project',
            path: '/sessions/session-1.jsonl',
          ),
        ),
        start: (launch) async {
          launches.add(launch);
          return server;
        },
        readHistory: (_) async => [
          (id: 'old', item: const UserMessageItem(text: 'Earlier question')),
        ],
      );
      events = [];
      kernel.events.listen(events.add);
      await ready();
      expect(launches.single.sessionPath, '/sessions/session-1.jsonl');
      expect(kernel.loadingHistory, isFalse);
      final history = events.whereType<HistoryPrepended>().single;
      expect(
        (history.items.single.$2 as UserMessageItem).text,
        'Earlier question',
      );
    },
  );

  test('restores only the active Pi branch after a rewind', () async {
    server = _FakePi();
    server.entries.addAll([
      {
        'id': 'u1',
        'type': 'message',
        'parentId': 'root',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'first'},
          ],
        },
      },
      {
        'id': 'u2',
        'type': 'message',
        'parentId': 'u1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'abandoned'},
          ],
        },
      },
      {
        'id': 'u3',
        'type': 'message',
        'parentId': 'u1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'replacement'},
          ],
        },
      },
    ]);
    server.setLeaf('u3');
    kernel.dispose();
    kernel = PiKernel(
      _descriptor,
      KernelContext(
        cwd: '/project',
        resume: SessionRecord(
          id: 'session-1',
          title: 'Earlier',
          updatedAt: DateTime(2026),
          cwd: '/project',
          path: '/sessions/session-1.jsonl',
        ),
      ),
      start: (launch) async {
        launches.add(launch);
        return server;
      },
      readHistory: (_) async => [
        (id: 'u1', item: const UserMessageItem(text: 'first')),
        (id: 'u2', item: const UserMessageItem(text: 'abandoned')),
        (id: 'u3', item: const UserMessageItem(text: 'replacement')),
      ],
    );
    events = [];
    kernel.events.listen(events.add);

    await ready();

    final history = events.whereType<HistoryPrepended>().single;
    expect(history.items.map((item) => item.$1), ['u1', 'u3']);
    expect(history.items.map((item) => (item.$2 as UserMessageItem).text), [
      'first',
      'replacement',
    ]);
  });

  test('starts Pi in plan mode and emits an approvable plan', () async {
    server = _FakePi();
    final building = _FakePi();
    kernel.dispose();
    kernel = PiKernel(
      _descriptor,
      KernelContext(
        cwd: '/project',
        settings: {KernelChoiceKind.mode.name: 'plan'},
      ),
      start: (launch) async {
        launches.add(launch);
        return launches.length == 1 ? server : building;
      },
    );
    events = [];
    kernel.events.listen(events.add);

    await ready();
    final pi = kernel;
    expect(pi.mode.selected, 'plan');
    expect(launches.single.planMode, isTrue);

    kernel.send(const KernelTurn(id: 'plan-turn', text: 'Plan the change'));
    await pumpEventQueue();
    server.emit({
      'type': 'message_end',
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': '# Implementation plan\n1. Add the adapter'},
        ],
      },
    });
    server.emit({'type': 'agent_settled'});
    await pumpEventQueue();

    final plan = events
        .whereType<ItemUpserted>()
        .map((event) => event.item)
        .whereType<PlanItem>()
        .single;
    expect(plan.status, PlanStatus.awaiting);
    expect(plan.title, 'Implementation plan');

    pi.startBuilding();
    await pumpEventQueue();
    expect(pi.mode.selected, 'agent');
    expect(launches, hasLength(2));
    expect(launches.last.planMode, isFalse);
    final approved = events
        .whereType<ItemUpserted>()
        .map((event) => event.item)
        .whereType<PlanItem>()
        .last;
    expect(approved.status, PlanStatus.approved);
    expect(approved.round, plan.round);

    kernel.send(const KernelTurn(id: 'build-turn', text: 'Build it'));
    await pumpEventQueue();
    final prompt = building.written.lastWhere(
      (message) => message['type'] == 'prompt',
    );
    expect('${prompt['message']}', contains('approved the plan'));
  });

  test('forks the active Pi branch at a user message', () async {
    server = _FakePi();
    server.entries.addAll([
      {
        'id': 'u1',
        'type': 'message',
        'parentId': 'root',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'first'},
          ],
        },
      },
      {
        'id': 'u2',
        'type': 'message',
        'parentId': 'u1',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'second'},
          ],
        },
      },
    ]);
    server.setLeaf('u2');
    Map<String, Object?>? captured;
    kernel.dispose();
    kernel = PiKernel(
      _descriptor,
      KernelContext(cwd: '/project'),
      start: (launch) async {
        launches.add(launch);
        return server;
      },
      forkSession:
          ({
            required cwd,
            required session,
            required into,
            required branch,
            before,
            required title,
          }) async {
            captured = {
              'cwd': cwd,
              'session': session,
              'into': into,
              'branch': branch,
              'before': before,
              'title': title,
            };
            return '/sessions/forked.jsonl';
          },
    );
    events = [];
    kernel.events.listen(events.add);

    await ready();
    expect(kernel.canFork, isTrue);
    final forked = await kernel.fork(before: 'u2', title: 'Copy');

    expect(forked?.path, '/sessions/forked.jsonl');
    expect(forked?.title, 'Copy');
    expect(captured?['before'], 'u2');
    expect(captured?['title'], 'Copy');
    expect(
      (captured?['branch'] as List<Map<String, Object?>>).map(
        (entry) => entry['id'],
      ),
      ['root', 'u1', 'u2'],
    );
  });

  test(
    'edited message survives rewind, resend and restart without its old branch',
    () async {
      await ready();
      kernel.send(const KernelTurn(id: 'original', text: 'Original question'));
      await pumpEventQueue();
      server.emit({'type': 'agent_settled'});
      await pumpEventQueue();

      expect(
        await kernel.rewind(itemId: 'original', index: 0, turns: 1),
        isTrue,
      );
      kernel.send(const KernelTurn(id: 'edited', text: 'Edited question'));
      await pumpEventQueue();
      server.emit({'type': 'agent_settled'});
      await pumpEventQueue();

      final nativeEntries = server.entries
          .map((entry) => Map.of(entry))
          .toList();
      kernel.dispose();
      server = _FakePi()
        ..entries.addAll(nativeEntries)
        ..setLeaf('pi-user-2');
      kernel = PiKernel(
        _descriptor,
        KernelContext(
          cwd: '/project',
          resume: SessionRecord(
            id: 'session-1',
            title: 'Edited conversation',
            updatedAt: DateTime(2026),
            cwd: '/project',
            path: '/sessions/session-1.jsonl',
          ),
        ),
        start: (launch) async {
          launches.add(launch);
          return server;
        },
        readHistory: (_) async => decodePiHistory([
          for (final entry in server.entries) jsonEncode(entry),
        ]),
      );
      events = [];
      kernel.events.listen(events.add);

      await ready();

      final history = events.whereType<HistoryPrepended>().single;
      expect(history.items.map((item) => (item.$2 as UserMessageItem).text), [
        'Edited question',
      ]);
      expect(launches.last.sessionPath, '/sessions/session-1.jsonl');
    },
  );

  test(
    'fails closed when the Pi permission extension reports an error',
    () async {
      await ready();
      server.emit({'type': 'extension_error', 'error': 'hook failed'});
      expect(kernel.health.status, KernelHealthStatus.failed);
      expect(kernel.health.message, 'Pi extension failed to load');
      expect(server.closed, isTrue);
    },
  );

  test('renames the native Pi session', () async {
    await ready();

    kernel.rename('A useful title');
    await pumpEventQueue();

    final rename = server.written.singleWhere(
      (message) => message['type'] == 'set_session_name',
    );
    expect(rename['name'], 'A useful title');
  });

  test('reports a failed process to the UI', () async {
    await ready();
    server.emit({
      'type': 'baocode_process_exit',
      'code': 1,
      'detail': 'missing API key',
    });
    expect(kernel.health.status, KernelHealthStatus.failed);
    expect(kernel.health.detail, 'missing API key');
  });
  testWidgets('migrates a remembered Claude default to Pi only once', (
    tester,
  ) async {
    final store = MemoryPreferenceStore({'kernel': 'claude-code'});
    final workspace = Workspace(
      kernels: [MockKernels.claudeCode, MockKernels.pi],
      preferences: store,
    );
    addTearDown(workspace.dispose);
    await tester.runAsync(workspace.load);
    expect(workspace.preferredKernel.id, 'pi');

    final kept = MemoryPreferenceStore({
      'kernel': 'claude-code',
      'piDefaultMigrated': true,
    });
    final unchanged = Workspace(
      kernels: [MockKernels.claudeCode, MockKernels.pi],
      preferences: kept,
    );
    addTearDown(unchanged.dispose);
    await tester.runAsync(unchanged.load);
    expect(unchanged.preferredKernel.id, 'claude-code');
  });

  test(
    'Claude auxiliary calls can be disabled before any CLI starts',
    () async {
      final previous = ClaudeAuxiliarySetting.enabled;
      ClaudeAuxiliarySetting.enabled = () => false;
      addTearDown(() => ClaudeAuxiliarySetting.enabled = previous);
      await expectLater(
        askClaudeHaiku('system', 'prompt'),
        throwsA(
          isA<ClaudeHaikuException>().having(
            (error) => error.message,
            'message',
            contains('disabled'),
          ),
        ),
      );
    },
  );

  test('kernels marked local-only are not selected for SSH projects', () {
    final session = ChatSession(
      kernel: _descriptor,
      kernels: [_descriptor, MockKernels.claudeCode],
      kernelContext: const KernelContext(cwd: 'ssh://host/project'),
      historyCount: 0,
    );
    addTearDown(session.dispose);
    expect(session.kernels.map((kernel) => kernel.id), ['claude-code']);
    expect(session.kernel.id, 'claude-code');
  });

  test('decodes Pi native history without treating state as messages', () {
    final records = decodePiHistory([
      jsonEncode({
        'type': 'session',
        'id': 's1',
        'cwd': '/project',
        'timestamp': '2026-01-01T00:00:00Z',
      }),
      jsonEncode({
        'type': 'message',
        'id': 'm1',
        'timestamp': '2026-01-01T00:00:01Z',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Hello Pi'},
          ],
        },
      }),
      jsonEncode({
        'type': 'message',
        'id': 'm2',
        'timestamp': '2026-01-01T00:00:02Z',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Hello back'},
          ],
        },
      }),
    ]);
    expect(records.map((record) => record.id), ['m1', 'm2:0']);
    expect((records.first.item as UserMessageItem).text, 'Hello Pi');
    expect((records.last.item as AssistantTextItem).raw, 'Hello back');
  });

  test('Pi history restores BaoCode tool kinds and tool results', () {
    const tool = ClaudeSdkTool(
      name: 'pi_history_render',
      description: 'History probe',
      inputSchema: {'type': 'object'},
      kind: ToolKind.read,
      run: _unusedSdkTool,
    );
    ClaudeSdkTools.register(tool);
    addTearDown(() => ClaudeSdkTools.unregister(tool.name));

    final records = decodePiHistory([
      jsonEncode({
        'type': 'message',
        'id': 'm1',
        'message': {
          'role': 'assistant',
          'content': [
            {
              'type': 'toolCall',
              'id': 'call-1',
              'name': 'mcp__baocode__pi_history_render',
              'arguments': {'path': 'a.dart'},
            },
          ],
        },
      }),
      jsonEncode({
        'type': 'message',
        'id': 'm2',
        'message': {
          'role': 'toolResult',
          'toolCallId': 'call-1',
          'toolName': 'mcp__baocode__pi_history_render',
          'isError': true,
          'content': [
            {'type': 'text', 'text': 'history output'},
          ],
        },
      }),
    ]);

    final item = records.single.item as ToolCallItem;
    expect(item.kind, ToolKind.read);
    expect(item.tool, tool.name);
    expect(item.status, ToolStatus.failed);
    expect(item.output, 'history output');
  });

  test('Pi history restores edit diff cards from tool results', () {
    final records = decodePiHistory([
      jsonEncode({
        'type': 'message',
        'id': 'm1',
        'message': {
          'role': 'assistant',
          'content': [
            {
              'type': 'toolCall',
              'id': 'call-edit',
              'name': 'edit',
              'arguments': {'path': 'lib/a.dart'},
            },
          ],
        },
      }),
      jsonEncode({
        'type': 'message',
        'id': 'm2',
        'message': {
          'role': 'toolResult',
          'toolCallId': 'call-edit',
          'toolName': 'edit',
          'isError': false,
          'content': [
            {'type': 'text', 'text': 'edited'},
          ],
          'details': {
            'patch': '--- lib/a.dart\n+++ lib/a.dart\n@@ -1,2 +1,2 @@\n keep\n-old\n+new\n',
          },
        },
      }),
    ]);
    expect(records, hasLength(2));
    expect(records.last.item, isA<CodeDiffItem>());
  });

  test('lists and deletes native Pi session files', () async {
    final dir = await Directory.systemTemp.createTemp('baocode-pi-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/session.jsonl');
    await file.writeAsString(
      [
        jsonEncode({
          'type': 'session',
          'id': 's1',
          'cwd': '/project',
          'timestamp': '2026-01-01T00:00:00Z',
        }),
        jsonEncode({
          'type': 'session_info',
          'id': 'info',
          'name': 'Named session',
          'timestamp': '2026-01-01T00:00:01Z',
        }),
        jsonEncode({
          'type': 'message',
          'id': 'm1',
          'timestamp': '2026-01-01T00:00:02Z',
          'message': {'role': 'user', 'content': 'First prompt'},
        }),
      ].join('\n'),
    );
    final storage = PiSessionStorage(root: dir);
    final projects = await storage.projects();
    expect(projects.single.path, '/project');
    expect(projects.single.sessions.single.title, 'Named session');
    expect((await storage.sessionsIn('/project')).single.id, 's1');
    await storage.delete('s1');
    expect(await file.exists(), isFalse);
  });
}

Future<Object> _unusedSdkTool(
  Map<String, Object?> input,
  ClaudeSdkCall call,
) async => '';

class _SlowPi extends _FakePi {
  bool _delayed = false;
  bool _closed = false;

  @override
  void write(Map<String, Object?> message) {
    if (!_delayed && message['type'] == 'get_state') {
      _delayed = true;
      Timer(const Duration(milliseconds: 20), () {
        if (!_closed) super.write(message);
      });
      return;
    }
    super.write(message);
  }

  @override
  void close() {
    _closed = true;
    super.close();
  }
}

class _FakePi implements PiTransport, PiTaskHost {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast(sync: true);
  final List<Map<String, Object?>> written = [];
  final Map<String, String> files = {};
  Object? promptDisposition;
  bool rejectRewind = false;
  bool closed = false;
  int _nextEntry = 0;
  String _leaf = 'root';
  final List<Map<String, Object?>> entries = [
    {'id': 'root', 'type': 'model_change', 'parentId': null},
  ];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void emit(Map<String, Object?> message) => _out.add(message);

  void setLeaf(String id) => _leaf = id;

  void _respond(String id, String type, Map<String, Object?> data) => emit({
    'id': id,
    'type': 'response',
    'command': type,
    'success': true,
    'data': data,
  });

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    final id = message['id'] as String;
    final type = message['type'] as String;
    switch (type) {
      case 'get_state':
        _respond(id, type, {
          'sessionId': 'session-1',
          'sessionFile': '/sessions/session-1.jsonl',
          'model': {
            'provider': 'mock',
            'id': 'model',
            'name': 'Model',
            'contextWindow': 200000,
          },
          'thinkingLevel': 'off',
          'isStreaming': false,
        });
      case 'get_available_models':
        _respond(id, type, {
          'models': [
            {
              'provider': 'mock',
              'id': 'model',
              'name': 'Model',
              'contextWindow': 200000,
            },
            {
              'provider': 'mock',
              'id': 'other',
              'name': 'Other',
              'contextWindow': 100000,
            },
          ],
        });
      case 'get_available_thinking_levels':
        _respond(id, type, {
          'levels': ['off', 'low', 'high'],
        });
      case 'get_commands':
        _respond(id, type, {
          'commands': const [
            {'name': 'baocode_rewind', 'description': 'Internal rewind'},
            {
              'name': 'skill:pdf',
              'description': 'Read PDFs',
              'source': 'skill',
            },
            {
              'name': 'skill:review',
              'description': 'Review changes',
              'source': 'skill',
            },
          ],
        });
      case 'get_entries':
        _respond(id, type, {'entries': entries, 'leafId': _leaf});
      case 'set_model':
        _respond(id, type, {
          'provider': message['provider'],
          'id': message['modelId'],
          'contextWindow': 100000,
        });
      case 'set_thinking_level':
      case 'set_session_name':
      case 'abort':
        _respond(id, type, {});
      case 'prompt':
        final text = message['message'];
        if (text is String && text.startsWith('/baocode_rewind ')) {
          final entryId = text.substring('/baocode_rewind '.length);
          final target = entries
              .where((entry) => entry['id'] == entryId)
              .firstOrNull;
          if (!rejectRewind && target != null) _leaf = '${target['parentId']}';
          _respond(id, type, {'disposition': 'handled'});
        } else {
          final entryId = 'pi-user-${++_nextEntry}';
          entries.add({
            'id': entryId,
            'type': 'message',
            'parentId': _leaf,
            'message': {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': text},
              ],
            },
          });
          _leaf = entryId;
          _respond(id, type, {'disposition': ?promptDisposition});
        }
      case 'extension_ui_response':
        return;
    }
  }

  @override
  Future<String?> readTextFile(String path) async => files[path];

  @override
  Future<({String text, int nextOffset})> readTextRange(
    String path,
    int offset,
    int maxBytes,
  ) async {
    final bytes = utf8.encode(files[path] ?? '');
    if (offset >= bytes.length) return (text: '', nextOffset: offset);
    final end = (offset + maxBytes).clamp(offset, bytes.length);
    return (
      text: utf8.decode(bytes.sublist(offset, end), allowMalformed: true),
      nextOffset: end,
    );
  }

  @override
  Future<void> writeTextFile(String path, String text) async =>
      files[path] = text;

  @override
  Future<void> get stopped => _out.done;

  @override
  void close() {
    closed = true;
    unawaited(_out.close());
  }
}
