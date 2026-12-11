import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/pi/mock_pi_transport.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explicit Pi model tests use the native Pi catalog', () async {
    const provider = ModelProvider(id: 'mock', name: 'Mock');
    const model = ProviderModel(id: 'pi-default');

    final answer = await testModelThroughKernel(
      provider,
      model,
      kernelId: 'pi',
      piTransport: (_) async => MockPiTransport(),
    );

    expect(answer, isA<ClaudeTimedAnswer>());
    expect(answer.text, contains('Pi is ready'));
  });
}
