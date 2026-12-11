import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/current_kernel.dart';
import 'package:baocode/kernel/pi/mock_pi_transport.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => CurrentKernel.select(null));

  test(
    'Pi-default model tests use BaoCode built-in core, not Pi or Claude CLI',
    () async {
      CurrentKernel.select('pi');
      const provider = ModelProvider(id: 'mock', name: 'Mock');
      const model = ProviderModel(id: 'upstream-only');
      bool? forced;
      var piCalled = false;

      final answer = await testModelThroughKernel(
        provider,
        model,
        piTransport: (_) async {
          piCalled = true;
          return MockPiTransport();
        },
        claudeTester: (provider, model, {cancel, forceBuiltin = false}) async {
          forced = forceBuiltin;
          return const ClaudeTimedAnswer(
            'ok',
            firstText: Duration(milliseconds: 1),
            lastText: Duration(milliseconds: 2),
          );
        },
      );

      expect(answer.text, 'ok');
      expect(forced, isTrue);
      expect(piCalled, isFalse);
    },
  );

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
