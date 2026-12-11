// The Customize page under a kernel that has fewer kinds of customization
// than Claude Code: Pi has skills, prompts (its commands), rules and MCP
// servers, and no subagents, hooks, plugins or auto memory. The page hides
// what the kernel has not, whatever the store lists, and offers a project's
// MCP servers where Pi keeps them (`.pi/mcp.json`).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/customize/customize_view.dart';
import 'package:baocode/workspace/workspace.dart';

/// A store that lists something of every kind, whatever the kernel: what
/// the page shows is then the page's choice, not the store's.
class _FullStore implements CustomizationStore {
  _FullStore({this.configFilePath, this.empty = false, this.extra = const []});

  /// What [configFile] says, when it does.
  final String? configFilePath;

  /// Whether it lists nothing, as a fresh install's would.
  final bool empty;

  /// More of some kinds: Claude Code's alone, a synced connector's or a
  /// project's local settings'.
  final List<Customization> extra;

  /// What [configFile] was asked for.
  final List<({CustomizationKind kind, CustomizationScope scope})> asked = [];

  static const _names = {
    CustomizationKind.plugins: 'deploy-plugin',
    CustomizationKind.mcps: 'docs',
    CustomizationKind.skills: 'pdf',
    CustomizationKind.subagents: 'reviewer',
    CustomizationKind.rules: 'AGENTS.md',
    CustomizationKind.memory: 'noted',
    CustomizationKind.commands: '/review',
    CustomizationKind.hooks: 'pre-commit',
  };

  @override
  String? get configDir => '/c';

  @override
  String? get homeDir => null;

  @override
  String Function()? get kernelId => null;

  @override
  bool get supported => true;

  @override
  bool get isLocal => true;

  @override
  p.Context get paths => p.context;

  @override
  Future<String> config() async => '/c';

  @override
  Future<String?> home() async => null;

  CustomizationScope _scopeOf(CustomizationKind kind) => switch (kind) {
    CustomizationKind.plugins => CustomizationScope.plugin,
    CustomizationKind.skills => CustomizationScope.user,
    _ => CustomizationScope.project,
  };

  @override
  Future<List<Customization>> list(
    CustomizationKind kind, {
    String? project,
  }) async => [
    if (!empty)
      Customization(
        kind: kind,
        scope: _scopeOf(kind),
        name: _names[kind]!,
        description: 'A ${kind.name}',
        path: '/c/${kind.name}/${_names[kind]}',
      ),
    ...extra.where((item) => item.kind == kind),
  ];

  @override
  Future<String> read(String path) async => '';

  @override
  Future<bool> exists(String path) async => true;

  @override
  Future<void> write(String path, String text) async {}

  @override
  Future<String?> configFile(
    CustomizationKind kind,
    CustomizationScope scope, {
    String? project,
  }) async {
    asked.add((kind: kind, scope: scope));
    return configFilePath;
  }

  @override
  Future<String?> commandFile(String name, {String? project}) async => null;

  @override
  Future<String> create(
    CustomizationKind kind,
    CustomizationScope scope,
    String name, {
    String? project,
  }) async => '/c/${kind.name}/$name';

  @override
  Future<void> delete(Customization item) async {}
}

Future<void> _pump(
  WidgetTester tester,
  _FullStore store, {
  String? kernelId,
  CustomizationKind kind = CustomizationKind.skills,
  Project? project,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CustomizeView(
          store: store,
          projects: [?project],
          project: project,
          kind: kind,
          kernelId: kernelId ?? 'claude-code',
          onClose: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const _allChips = [
  'Plugins',
  'MCPs',
  'Skills',
  'Subagents',
  'Rules',
  'Memory',
  'Commands',
  'Hooks',
];

void main() {
  testWidgets('Pi Customize has a chip for the kinds Pi has, and no other', (
    tester,
  ) async {
    await _pump(tester, _FullStore(), kernelId: 'pi');

    for (final chip in ['MCPs', 'Skills', 'Rules', 'Commands']) {
      expect(find.text(chip), findsOneWidget, reason: 'Pi has $chip');
    }
    // Held back even though the store lists one of each: the page's own
    // choice, not a store that finds none.
    for (final chip in ['Plugins', 'Subagents', 'Memory', 'Hooks']) {
      expect(find.text(chip), findsNothing, reason: 'Pi has no $chip');
    }
  });

  testWidgets('Claude Code keeps a chip for every kind', (tester) async {
    await _pump(tester, _FullStore());

    for (final chip in _allChips) {
      expect(find.text(chip), findsOneWidget, reason: chip);
    }
  });

  testWidgets('Pi Customize opens on a kind it has when asked for one it has '
      'not', (tester) async {
    await _pump(
      tester,
      _FullStore(),
      kernelId: 'pi',
      kind: CustomizationKind.plugins,
    );

    // Skills, the kind the page opens on, not the plugins asked for.
    expect(find.text('Plugins'), findsNothing);
    expect(find.text('pdf'), findsOneWidget);
  });

  testWidgets('Pi Customize shows no claude.ai-synced or local scopes', (
    tester,
  ) async {
    final project = Project('app', '/p/app');
    // Claude Code's own: a connector synced from claude.ai, and a rule of
    // the project's alone.
    final store = _FullStore(
      extra: const [
        Customization(
          kind: CustomizationKind.mcps,
          scope: CustomizationScope.synced,
          name: 'github',
          description: 'A claude.ai connector',
          path: '/c/.claude.json',
          editable: false,
        ),
        Customization(
          kind: CustomizationKind.rules,
          scope: CustomizationScope.local,
          name: 'scratch.md',
          description: 'Only mine',
          path: '/p/app/.claude/rules/scratch.md',
        ),
      ],
    );
    await _pump(
      tester,
      store,
      kernelId: 'pi',
      kind: CustomizationKind.mcps,
      project: project,
    );

    expect(find.text('Project'), findsOneWidget);
    expect(find.text('github'), findsNothing);
    expect(find.text('Synced from claude.ai'), findsNothing);
    expect(find.text('Local'), findsNothing);

    await tester.tap(find.text('Rules'));
    await tester.pumpAndSettle();
    expect(find.text('Project'), findsOneWidget);
    expect(find.text('scratch.md'), findsNothing);
    expect(find.text('Local'), findsNothing);
  });

  testWidgets('Claude Code keeps the claude.ai-synced and local scopes', (
    tester,
  ) async {
    final project = Project('app', '/p/app');
    final store = _FullStore(
      extra: const [
        Customization(
          kind: CustomizationKind.mcps,
          scope: CustomizationScope.synced,
          name: 'github',
          description: 'A claude.ai connector',
          path: '/c/.claude.json',
          editable: false,
        ),
      ],
    );
    await _pump(tester, store, kind: CustomizationKind.mcps, project: project);

    expect(find.text('github'), findsOneWidget);
    expect(find.text('Synced from claude.ai'), findsOneWidget);
    expect(find.text('Local'), findsOneWidget);
  });

  testWidgets('Pi can edit its user-level mcp.json', (tester) async {
    final store = _FullStore(configFilePath: '/home/.pi/agent/mcp.json');
    await _pump(tester, store, kernelId: 'pi', kind: CustomizationKind.mcps);

    expect(find.text('Edit mcp.json'), findsOneWidget);
    await tester.tap(find.text('Edit mcp.json'));
    await tester.pumpAndSettle();
    expect(
      store.asked,
      contains((kind: CustomizationKind.mcps, scope: CustomizationScope.user)),
    );
  });

  testWidgets("Pi offers a project's MCP servers in its .pi/mcp.json", (
    tester,
  ) async {
    final project = Project('app', '/p/app');
    final store = _FullStore(
      configFilePath: p.join('/p/app', '.pi', 'mcp.json'),
    );
    await _pump(
      tester,
      store,
      kernelId: 'pi',
      kind: CustomizationKind.mcps,
      project: project,
    );

    // Pi's own file, named as such rather than Claude Code's `.mcp.json`.
    expect(find.text('Edit ${p.join('.pi', 'mcp.json')}'), findsOneWidget);
    expect(find.text('Edit .mcp.json'), findsNothing);

    await tester.tap(find.text('Edit ${p.join('.pi', 'mcp.json')}'));
    await tester.pumpAndSettle();
    // Opened through the store, which knows where Pi keeps it.
    expect(store.asked, [
      (kind: CustomizationKind.mcps, scope: CustomizationScope.project),
    ]);
  });

  testWidgets('Claude Code keeps a project MCP server config in .mcp.json', (
    tester,
  ) async {
    final project = Project('app', '/p/app');
    final store = _FullStore(configFilePath: p.join('/p/app', '.mcp.json'));
    await _pump(tester, store, kind: CustomizationKind.mcps, project: project);

    expect(find.text('Edit .mcp.json'), findsOneWidget);
  });

  testWidgets("Pi's empty MCP groups name no Claude Code file", (tester) async {
    final project = Project('app', '/p/app');
    await _pump(
      tester,
      _FullStore(empty: true),
      kernelId: 'pi',
      kind: CustomizationKind.mcps,
      project: project,
    );

    // The project's group still shows, with the way to add servers to it.
    expect(find.text('Project'), findsOneWidget);
    expect(find.text('Edit ${p.join('.pi', 'mcp.json')}'), findsOneWidget);
    expect(find.text('Nothing here yet'), findsNWidgets(2));
    // No hint naming Claude Code's `.mcp.json` (or `claude mcp add`): Pi's
    // own file is the one offered above.
    expect(find.textContaining('.mcp.json'), findsNothing);
    expect(find.textContaining('claude mcp add'), findsNothing);
  });
}
