import 'dart:io';

import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:bao_agent/src/testing/fake_api.dart';
import 'package:flutter_test/flutter_test.dart';

/// The sample data a test or a demo runs on: a mock's models, a fake API's
/// catalog, the site's recording. None of them offers one vendor's newest
/// models as the app's own.
Future<List<Map<String, Object?>>> _mockModels() async {
  final transport = MockClaudeCodeTransport();
  final answers = <Map<String, Object?>>[];
  final subscription = transport.messages.listen(answers.add);
  addTearDown(subscription.cancel);
  transport.write({
    'type': 'control_request',
    'request_id': 'models',
    'request': {'subtype': 'initialize'},
  });
  await Future<void>.delayed(Duration.zero);
  final response = (answers.single['response'] as Map)['response'] as Map;
  return [
    for (final model in response['models'] as List) (model as Map).cast(),
  ];
}

void main() {
  test('the mock Claude Code offers a neutral sample of models', () async {
    final models = await _mockModels();

    expect(models, isNotEmpty);
    for (final model in models) {
      for (final field in const ['value', 'resolvedModel', 'displayName']) {
        expect(
          '${model[field]}'.toLowerCase().contains('claude'),
          isFalse,
          reason: 'the mock still offers ${model[field]}',
        );
      }
    }
    expect(
      models.map((model) => model['value']),
      containsAll(const ['default', 'deepseek', 'gpt']),
    );
  });

  test('the fake API lists neutral models', () async {
    final api = await FakeApi.start();
    addTearDown(api.close);

    expect(api.models, isNotEmpty);
    for (final model in api.models) {
      expect('${model['id']}'.toLowerCase().contains('claude'), isFalse);
      expect(
        '${model['display_name']}'.toLowerCase().contains('claude'),
        isFalse,
      );
    }
  });

  test('the showcase transport uses the neutral mock catalog', () {
    final source = File('tool/showcase/show_transport.dart').readAsStringSync();
    expect(source, contains('MockClaudeCodeTransport.models'));
    expect(
      RegExp(r'claude-(?:opus|sonnet|haiku|fable)-').hasMatch(source),
      isFalse,
    );
  });

  test('the site\'s demo shows neutral models', () {
    final demo = File('site/flutter-window.js').readAsStringSync();

    for (final name in const [
      'Opus 5.5',
      'Sonnet 5.5',
      'Haiku 5.5',
      'claude-opus-5-5',
    ]) {
      expect(demo.contains(name), isFalse, reason: 'the demo shows $name');
    }
  });
}
