import 'package:baocode/kernel/pi/pi_permission_extension.dart';
import 'package:baocode/kernel/pi/pi_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('maps workspace folders, prompt and tool policy to Pi arguments', () {
    const launch = PiLaunch(
      cwd: '/work/root',
      sessionPath: '/sessions/current.jsonl',
      additionalDirectories: ['/work/one', '/work/two'],
      instructions: 'Use the workspace plan.',
      tools: ['Read', 'Bash', 'Glob'],
      allowedTools: ['Read', 'Bash(npm run:*)'],
      approvesAll: true,
    );

    expect(piLaunchArguments(launch), [
      '--mode',
      'rpc',
      '--session',
      '/sessions/current.jsonl',
      '--append-system-prompt',
      'Additional workspace directories:\n- /work/one\n- /work/two\n\nUse the workspace plan.',
      '--tools',
      'read,bash,find,mcp__baocode__*',
    ]);
    expect(piWorkspaceTools(launch), [
      'read',
      'bash',
      'find',
      'mcp__baocode__*',
    ]);
    expect(piAllowedTools(launch.allowedTools), ['read', 'bash(npm run:*)']);
    expect(piToolAllowed(piAllowedTools(launch.allowedTools), 'read'), isTrue);
    expect(piToolAllowed(piAllowedTools(launch.allowedTools), 'bash'), isFalse);
  });

  test('supports replacing the prompt and excluding user MCP servers', () {
    const launch = PiLaunch(
      cwd: '/work/root',
      instructions: 'Only this prompt.',
      ownPrompt: true,
      tools: ['Read'],
      exposeMcp: false,
    );

    expect(piLaunchArguments(launch), [
      '--mode',
      'rpc',
      '--system-prompt',
      'Only this prompt.',
      '--tools',
      'read',
      '--exclude-tools',
      'mcp__*',
    ]);
  });

  test('an empty workspace tool list keeps only BaoCode MCP tools', () {
    const launch = PiLaunch(cwd: '/work/root', tools: []);

    expect(piLaunchArguments(launch), [
      '--mode',
      'rpc',
      '--tools',
      'mcp__baocode__*',
    ]);
    expect(piLaunchArguments(launch.copyWith(exposeMcp: false)), [
      '--mode',
      'rpc',
      '--no-tools',
    ]);
  });

  test('an auxiliary run asks Pi to keep no session', () {
    const auxiliary = PiLaunch(
      cwd: '/work/root',
      persistSession: false,
    );

    expect(piLaunchArguments(auxiliary), ['--mode', 'rpc', '--no-session']);
    // The shape an auxiliary run actually launches with: read-only, no tools.
    expect(
      piLaunchArguments(
        auxiliary.copyWith(
          permissionMode: PiPermissionMode.readOnly,
          exposeMcp: false,
        ),
      ),
      ['--mode', 'rpc', '--no-session'],
    );
    // A conversation keeps its session file, and a new one asks for none here.
    expect(
      piLaunchArguments(
        const PiLaunch(cwd: '/work/root', sessionPath: '/sessions/a.jsonl'),
      ),
      ['--mode', 'rpc', '--session', '/sessions/a.jsonl'],
    );
    expect(piLaunchArguments(const PiLaunch(cwd: '/work/root')), [
      '--mode',
      'rpc',
    ]);
  });

  test('projects workspace enforcement into the permission extension', () {
    final source = piExtensionSource(
      additionalDirectories: ['/work/one'],
      toolAllowlist: const ['read', 'mcp__baocode__*'],
      allowedTools: const ['read'],
      approvesAll: true,
    );

    expect(source, contains('BAOCODE_WORKSPACE_DIRS = ["/work/one"]'));
    expect(
      source,
      contains('BAOCODE_TOOL_ALLOWLIST = ["read","mcp__baocode__*"]'),
    );
    expect(source, contains('BAOCODE_ALLOWED_TOOLS = ["read"]'));
    expect(source, contains('BAOCODE_APPROVES_ALL = true'));
    expect(source, contains('workspaceToolAllowed(event.toolName)'));
    expect(
      source,
      contains('if (allowedTool(event.toolName, event.input)) return;'),
    );
  });
}
