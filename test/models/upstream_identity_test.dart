import 'package:baocode/models/magpie.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/upstream.dart';
import 'package:flutter_test/flutter_test.dart';

/// P2 of docs/claude-hardcoding-audit.md: Claude Code's own identity goes to
/// Claude's upstreams alone. Pi's upstreams, and the app's own — an
/// OpenAI-compatible gateway, Gemini's, magpie's — are asked as BaoCode's, not
/// as a client they are not (a Pi session is not Claude Code's).
void main() {
  ModelProvider at(String url, [ProviderProtocol? protocol]) => ModelProvider(
    id: 'p',
    name: 'P',
    baseUrl: url,
    protocol: protocol ?? ProviderProtocol.anthropic,
  );

  group('Claude\'s own upstreams are asked as Claude Code', () {
    final claude = {
      'Anthropic\'s API': at('https://api.anthropic.com'),
      // A relay of Claude's models: some serve clients that look like its
      // CLI alone (agentrouter.org answers 401 to any other).
      'a relay\'s Messages API': at('https://gw.example/anthropic'),
      'a relay set up for Claude\'s models only': at(
        'https://api.moonshot.ai/anthropic/',
      ),
    };

    for (final MapEntry(key: name, value: provider) in claude.entries) {
      test(name, () {
        expect(speaksAsClaude(provider), isTrue);
        expect(upstreamUserAgent(provider), claudeCodeUserAgent);
        expect(
          upstreamHeaders(provider, 'k')['user-agent'],
          claudeCodeUserAgent,
        );
      });
    }
  });

  group('every other upstream is asked as BaoCode\'s own', () {
    final others = {
      'an OpenAI-compatible gateway': at(
        'https://gw.example/v1',
        ProviderProtocol.openaiChat,
      ),
      'an OpenAI Responses upstream': at(
        'https://api.openai.com/v1',
        ProviderProtocol.openaiResponses,
      ),
      'Gemini\'s API': at(
        'https://generativelanguage.googleapis.com/v1beta',
        ProviderProtocol.gemini,
      ),
      'ChatGPT\'s (Codex)': ModelProvider(
        id: 'c',
        name: 'C',
        protocol: ProviderProtocol.codex,
      ),
      'the Antigravity CLI': ModelProvider(
        id: 'g',
        name: 'G',
        protocol: ProviderProtocol.agy,
      ),
      // Its gateway speaks Messages API for every model in it, and asks
      // BaoCode by name (see Magpie.alias).
      'magpie\'s gateway': Magpie.provider('magpie'),
    };

    for (final MapEntry(key: name, value: provider) in others.entries) {
      test(name, () {
        expect(speaksAsClaude(provider), isFalse);
        expect(upstreamUserAgent(provider), baoCodeUserAgent);
        expect(upstreamHeaders(provider, 'k')['user-agent'], baoCodeUserAgent);
        // Not Claude Code's in any spelling.
        expect(
          upstreamHeaders(provider, 'k')['user-agent'],
          isNot(startsWith('claude-cli/')),
        );
      });
    }
  });

  test('an upstream\'s own user agent stands: its settings may name a '
      'client of its own', () {
    final provider = at(
      'https://gw.example/v1',
      ProviderProtocol.openaiChat,
    ).copyWith(headers: {'user-agent': 'acme-client/2'});
    expect(upstreamUserAgent(provider), baoCodeUserAgent);
    expect(customUpstreamHeaders(provider)['user-agent'], 'acme-client/2');
    // And Claude's own: an Anthropic-compatible relay that asks for another
    // client by name.
    final claude = at('https://gw.example/anthropic')
        .copyWith(headers: {'user-agent': 'relay-client/1'});
    expect(speaksAsClaude(claude), isTrue);
    expect(customUpstreamHeaders(claude)['user-agent'], 'relay-client/1');
  });

  test('the key\'s header is unchanged: x-api-key to Anthropic\'s, a '
      'bearer token elsewhere', () {
    expect(upstreamHeaders(at('https://api.anthropic.com'), 'k'), {
      'user-agent': claudeCodeUserAgent,
      'anthropic-version': '2023-06-01',
      'x-api-key': 'k',
    });
    expect(
      upstreamHeaders(
        at('https://api.openai.com', ProviderProtocol.openaiChat),
        'k',
      ),
      {'user-agent': baoCodeUserAgent, 'authorization': 'Bearer k'},
    );
    expect(
      upstreamHeaders(
        at(
          'https://generativelanguage.googleapis.com/v1beta',
          ProviderProtocol.gemini,
        ),
        'k',
      ),
      {'user-agent': baoCodeUserAgent, 'x-goog-api-key': 'k'},
    );
  });
}
