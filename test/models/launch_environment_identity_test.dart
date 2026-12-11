import 'package:baocode/models/launch_environment.dart';
import 'package:baocode/models/magpie.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:bao_agent/bao_agent.dart'
    show claudeIdentityVariable, requestHints;
import 'package:flutter_test/flutter_test.dart';

/// P2 of docs/claude-hardcoding-audit.md: whether a session's requests go as
/// Claude Code's is the upstream's answer, told to the built-in core in its
/// environment ([claudeIdentityVariable], read by `requestHints`). Claude's
/// own keeps it; Pi's upstreams, and the app's own, do not — and none stands
/// from the user's own environment either.
void main() {
  const gateway = ModelProvider(
    id: 'gw',
    name: 'Gateway',
    protocol: ProviderProtocol.openaiChat,
    baseUrl: 'https://gw.example.com/v1',
  );

  test('a session on Claude\'s upstream says so', () {
    for (final provider in const [
      ModelProvider(id: 'a', name: 'A', baseUrl: 'https://api.anthropic.com'),
      ModelProvider(
        id: 'r',
        name: 'Relay',
        baseUrl: 'https://api.moonshot.ai/anthropic/',
      ),
    ]) {
      final env = launchEnvironment(
        provider: provider,
        model: 'claude-sonnet-4-5',
        key: 'sk',
      );
      expect(env[claudeIdentityVariable], '1', reason: provider.baseUrl);
    }
  });

  test('a session on any other upstream says it is BaoCode\'s own, set '
      'empty rather than left to the user\'s environment', () {
    for (final provider in [gateway, Magpie.provider('magpie')]) {
      final env = launchEnvironment(
        provider: provider,
        model: 'gpt-5',
        key: 'sk',
        proxy: (baseUrl: 'http://127.0.0.1:5000/p/gw', token: 'tok'),
      );
      expect(env.containsKey(claudeIdentityVariable), isTrue);
      expect(env[claudeIdentityVariable], '', reason: provider.id);
    }
  });

  test('the environment\'s own value is over it, as a provider\'s extra '
      'environment goes last', () {
    final env = launchEnvironment(
      provider: gateway.copyWith(env: {claudeIdentityVariable: '1'}),
      model: 'gpt-5',
      key: 'sk',
      proxy: (baseUrl: 'http://127.0.0.1:5000/p/gw', token: 'tok'),
    );
    expect(env[claudeIdentityVariable], '1');
  });

  test('the built-in core\'s requests follow it: Claude Code\'s names on '
      'Claude\'s upstream, none of them on any other', () {
    const claude = ModelProvider(
      id: 'a',
      name: 'A',
      baseUrl: 'https://api.anthropic.com',
    );
    expect(
      requestHints(
        launchEnvironment(provider: claude, model: 'm', key: 'k'),
        requestClass: 'subagent',
        agentId: 'a1',
      ),
      {'x-claude-code-agent-id': 'a1'},
    );
    expect(
      requestHints(
        launchEnvironment(
          provider: gateway,
          model: 'gpt-5',
          key: 'sk',
          proxy: (baseUrl: 'http://127.0.0.1:5000/p/gw', token: 'tok'),
          recordUsage: true,
        ),
        requestClass: 'subagent',
        agentId: 'a1',
      ),
      // What the app's own proxy asked for, which passes none of it on:
      // Claude Code's subagent id is not among them.
      {'x-claude-code-request-class': 'subagent'},
    );
  });
}
