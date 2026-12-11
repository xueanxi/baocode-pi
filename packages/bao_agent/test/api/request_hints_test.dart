import 'package:bao_agent/bao_agent.dart';
import 'package:flutter_test/flutter_test.dart';

/// P2 of docs/claude-hardcoding-audit.md: Claude Code's own names for a
/// request (`x-claude-code-*`) go to Claude's upstream alone. A session on any
/// other upstream — Pi's, an OpenAI-compatible gateway's — is not Claude
/// Code's, and sends none of them; what BaoCode's model proxy asks for
/// (`CLAUDE_CODE_GATEWAY_HINT_HEADERS`) it takes itself, before the upstream.
void main() {
  test('a session on Claude\'s upstream goes as Claude Code\'s, a subagent\'s '
      'id with it', () {
    expect(
      requestHints(
        const {claudeIdentityVariable: '1'},
        requestClass: 'subagent',
        agentId: 'a1',
      ),
      {'x-claude-code-agent-id': 'a1'},
    );
  });

  test('a direct Anthropic session keeps Claude attribution by default', () {
    expect(
      requestHints(
        const {'ANTHROPIC_BASE_URL': 'https://api.anthropic.com'},
        requestClass: 'subagent',
        agentId: 'a1',
      ),
      {'x-claude-code-agent-id': 'a1'},
    );
    expect(requestHints(const {}, requestClass: 'subagent', agentId: 'a1'), {
      'x-claude-code-agent-id': 'a1',
    });
  });

  test(
    'a session on any other upstream sends none of Claude Code\'s names',
    () {
      for (final environment in const <Map<String, String>>[
        {claudeIdentityVariable: ''},
        {claudeIdentityVariable: '0'},
        {claudeIdentityVariable: 'false'},
        {'ANTHROPIC_BASE_URL': 'https://gateway.example/anthropic'},
      ]) {
        expect(
          requestHints(
            environment,
            requestClass: 'subagent',
            agentId: 'a1',
            agentType: 'Explore',
          ),
          isEmpty,
          reason: '$environment',
        );
      }
    },
  );

  test('what the proxy asks for is sent to it, whatever the upstream: it '
      'passes none of it on', () {
    const hints = {'CLAUDE_CODE_GATEWAY_HINT_HEADERS': '1'};
    expect(
      requestHints(
        {...hints, claudeIdentityVariable: '1'},
        requestClass: 'subagent',
        agentId: 'a1',
        agentType: 'Explore',
      ),
      {
        'x-claude-code-agent-id': 'a1',
        'x-claude-code-request-class': 'subagent',
        'x-claude-code-agent-type': 'Explore',
      },
    );
    expect(
      requestHints({
        ...hints,
        claudeIdentityVariable: '',
      }, requestClass: 'main'),
      {'x-claude-code-request-class': 'main'},
    );
  });

  test('an agent id goes with Claude\'s own names only: off, it is left out '
      'even where the proxy asks', () {
    expect(
      requestHints(
        const {
          claudeIdentityVariable: '',
          'CLAUDE_CODE_GATEWAY_HINT_HEADERS': '1',
        },
        requestClass: 'subagent',
        agentId: 'a1',
      ),
      {'x-claude-code-request-class': 'subagent'},
    );
  });
}
