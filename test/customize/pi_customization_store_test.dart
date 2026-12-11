import 'dart:convert';
import 'dart:io';

import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;
  late String config;
  late String project;
  late CustomizationStore store;

  void write(String path, String text) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('pi-customize');
    config = p.join(temp.path, 'home', '.pi', 'agent');
    project = p.join(temp.path, 'app');
    store = CustomizationStore(
      configDir: config,
      homeDir: p.join(temp.path, 'home'),
      kernelId: () => 'pi',
    );
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('Pi skills, prompts, rules and MCP servers use Pi paths', () async {
    write(
      p.join(config, 'skills', 'pdf', 'SKILL.md'),
      '---\nname: pdf\ndescription: Reads PDFs\n---\n',
    );
    write(
      p.join(project, '.pi', 'skills', 'deploy', 'SKILL.md'),
      '---\nname: deploy\ndescription: Deploys\n---\n',
    );
    write(p.join(config, 'prompts', 'review.md'), 'Review it.\n');
    write(p.join(project, '.pi', 'prompts', 'ship.md'), 'Ship it.\n');
    write(p.join(config, 'AGENTS.md'), 'Be brief.\n');
    write(p.join(project, 'AGENTS.md'), 'Use Dart.\n');
    write(
      p.join(config, 'mcp.json'),
      jsonEncode({
        'mcpServers': {
          'docs': {'url': 'https://example.com/mcp'},
        },
      }),
    );
    write(
      p.join(project, '.pi', 'mcp.json'),
      jsonEncode({
        'mcpServers': {
          'local': {'command': 'local-mcp'},
        },
      }),
    );

    expect(
      (await store.list(
        CustomizationKind.skills,
        project: project,
      )).map((item) => item.name),
      ['pdf', 'deploy'],
    );
    expect(
      (await store.list(
        CustomizationKind.commands,
        project: project,
      )).map((item) => item.name),
      ['/review', '/ship'],
    );
    expect(
      (await store.list(
        CustomizationKind.rules,
        project: project,
      )).map((item) => item.name),
      ['AGENTS.md', 'AGENTS.md'],
    );
    expect(
      (await store.list(
        CustomizationKind.mcps,
        project: project,
      )).map((item) => item.name),
      ['docs', 'local'],
    );
    expect(
      await store.configFile(CustomizationKind.mcps, CustomizationScope.user),
      p.join(config, 'mcp.json'),
    );
    expect(
      await store.configFile(
        CustomizationKind.mcps,
        CustomizationScope.project,
        project: project,
      ),
      p.join(project, '.pi', 'mcp.json'),
    );
    expect(await store.list(CustomizationKind.subagents), isEmpty);
    expect(await store.list(CustomizationKind.hooks), isEmpty);
    expect(await store.list(CustomizationKind.plugins), isEmpty);
    expect(
      await store.list(CustomizationKind.memory, project: project),
      isEmpty,
    );
  });

  test('Pi creation writes skills and prompts under .pi', () async {
    final skill = await store.create(
      CustomizationKind.skills,
      CustomizationScope.project,
      'pdf',
      project: project,
    );
    final prompt = await store.create(
      CustomizationKind.commands,
      CustomizationScope.project,
      'ship',
      project: project,
    );

    expect(skill, p.join(project, '.pi', 'skills', 'pdf', 'SKILL.md'));
    expect(prompt, p.join(project, '.pi', 'prompts', 'ship.md'));
    expect(File(skill).existsSync(), isTrue);
    expect(File(prompt).existsSync(), isTrue);
  });
}
