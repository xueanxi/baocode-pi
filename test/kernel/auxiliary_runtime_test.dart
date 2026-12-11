import 'package:baocode/kernel/auxiliary_runtime.dart';
import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/current_kernel.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/pi/mock_pi_transport.dart';
import 'package:baocode/kernel/pi/pi_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => CurrentKernel.select(null));

  test(
    'auxiliary work uses the selected Pi kernel and its own model',
    () async {
      CurrentKernel.select('pi');
      MockPiTransport? started;

      final answer = await askAuxiliary(
        'Answer briefly.',
        'Say hello.',
        model: '@mock/pi-default',
        cwd: r'C:\work',
        piTransport: (_) async {
          started = MockPiTransport();
          return started!;
        },
      );

      expect(answer, contains('Pi is ready'));
      expect(
        started!.written.map((message) => message['type']),
        containsAllInOrder(['get_available_models', 'set_model', 'prompt']),
      );
    },
  );

  test(
    'Pi auxiliary falls back to its current model for a BaoCode upstream',
    () async {
      CurrentKernel.select('pi');
      MockPiTransport? started;

      final answer = await askAuxiliary(
        'Answer briefly.',
        'Say hello.',
        model: '@bao/upstream-only',
        exact: true,
        cwd: r'C:\work',
        piTransport: (_) async {
          started = MockPiTransport();
          return started!;
        },
      );

      expect(answer, contains('Pi is ready'));
      expect(
        started!.written.where((message) => message['type'] == 'set_model'),
        isEmpty,
      );
    },
  );

  test('Pi auxiliary launches honor shared Customize switches', () async {
    final previous = ExtensionSwitches.current;
    ExtensionSwitches.current = () => const ExtensionSwitches(
      disabledSkills: {'review'},
      disabledServers: {'example'},
    );
    addTearDown(() => ExtensionSwitches.current = previous);
    CurrentKernel.select('pi');
    PiLaunch? launch;

    await askAuxiliary(
      'Answer briefly.',
      'Say hello.',
      piTransport: (incoming) async {
        launch = incoming;
        return MockPiTransport();
      },
    );

    expect(launch?.switches.disabledSkills, {'review'});
    expect(launch?.switches.disabledServers, {'example'});
  });

  test(
    'Pi file-read clarification is expressed as a read-only instruction',
    () async {
      CurrentKernel.select('pi');
      MockPiTransport? started;

      await askAuxiliary(
        'Clarify the stash.',
        'What is missing?',
        cwd: r'C:\work',
        tools: const ClaudeHaikuTools(
          directory: r'C:\work',
          readable: [r'C:\shared'],
        ),
        piTransport: (_) async {
          started = MockPiTransport();
          return started!;
        },
      );

      final prompt =
          started!.written.singleWhere(
                (message) => message['type'] == 'prompt',
              )['message']
              as String;
      expect(prompt, contains(r'C:\shared'));
      expect(prompt.toLowerCase(), contains('read-only'));
    },
  );
}
