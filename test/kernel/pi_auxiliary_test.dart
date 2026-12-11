import 'dart:async';
import 'dart:typed_data';

import 'package:baocode/chat/chat_models.dart';

import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/pi/mock_pi_transport.dart';
import 'package:baocode/kernel/pi/pi_auxiliary.dart';
import 'package:baocode/kernel/pi/pi_transport.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'asks Pi once with its system and prompt and selects the model',
    () async {
      MockPiTransport? started;
      PiLaunch? launch;
      Future<PiTransport> start(PiLaunch incoming) async {
        launch = incoming;
        started = MockPiTransport();
        return started!;
      }

      final answer = await askPi(
        'Answer briefly.',
        'Say hello.',
        model: 'mock/pi-default',
        cwd: r'C:\work',
        transportFactory: start,
      );

      expect(answer, contains('Pi is ready'));
      expect(launch?.exposeMcp, isFalse);
      expect(launch?.permissionMode, PiPermissionMode.readOnly);
      // Not a conversation: nothing for the project's session list to find.
      expect(launch?.persistSession, isFalse);
      expect(launch?.sessionArguments, ['--no-session']);
      final commands = started!.written
          .map((message) => message['type'])
          .toList();
      expect(
        commands,
        containsAllInOrder(['get_available_models', 'set_model', 'prompt']),
      );
      final prompt = started!.written.singleWhere(
        (message) => message['type'] == 'prompt',
      );
      expect(prompt['message'], 'Answer briefly.\n\nSay hello.');
    },
  );

  test('a continued conversation keeps its session, an auxiliary one not', () {
    expect(
      const PiLaunch(
        cwd: r'C:\work',
        sessionPath: r'C:\s\one.jsonl',
      ).sessionArguments,
      ['--session', r'C:\s\one.jsonl'],
    );
    expect(const PiLaunch(cwd: r'C:\work').sessionArguments, isEmpty);
    expect(
      const PiLaunch(
        cwd: r'C:\work',
        persistSession: false,
      ).copyWith(persistSession: true).sessionArguments,
      isEmpty,
    );
  });

  test(
    'keeps a Pi auxiliary call under its conversation as auxiliary',
    () async {
      final previous = UsageLedger.current;
      final ledger = UsageLedger.current = UsageLedger(MemoryUsageStorage());
      addTearDown(() {
        ledger.dispose();
        UsageLedger.current = previous;
      });

      await askPi(
        'Answer briefly.',
        'Say hello.',
        session: 'conversation-1',
        transportFactory: (_) async => MockPiTransport(),
      );

      ledger.flush();
      final calls = await ledger.ofSession('conversation-1');
      expect(calls, hasLength(1));
      final call = calls.single;
      expect(call.requestClass, UsageClass.auxiliary);
      expect(call.session, 'conversation-1');
      expect(call.input, 12);
      expect(call.output, greaterThan(0));
      expect(call.reportedCostUsd, isNull);
    },
  );

  test('fallback usage is attributed to Pi current model', () async {
    final previous = UsageLedger.current;
    final ledger = UsageLedger.current = UsageLedger(MemoryUsageStorage());
    addTearDown(() {
      ledger.dispose();
      UsageLedger.current = previous;
    });

    await askPi(
      'Answer briefly.',
      'Say hello.',
      model: 'bao/upstream-only',
      allowModelFallback: true,
      session: 'conversation-1',
      transportFactory: (_) async => MockPiTransport(),
    );

    ledger.flush();
    final call = (await ledger.ofSession('conversation-1')).single;
    expect((call.provider, call.model), ('mock', 'pi-default'));
  });

  test('fails closed when the Pi extension cannot load', () async {
    final transport = MockPiTransport();
    final answer = askPi(
      'Answer briefly.',
      'Say hello.',
      transportFactory: (_) async => transport,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    transport.emit({
      'type': 'extension_error',
      'error': 'extension failed to load',
    });

    await expectLater(
      answer,
      throwsA(
        isA<ClaudeHaikuException>().having(
          (error) => error.toString(),
          'message',
          contains('extension failed to load'),
        ),
      ),
    );
  });

  test('process exit settles even when Pi never answers the prompt', () async {
    final transport = _NoPromptTransport();
    final answer = askPi(
      'Answer briefly.',
      'Say hello.',
      transportFactory: (_) async => transport,
    );

    await expectLater(
      answer.timeout(const Duration(seconds: 1)),
      throwsA(
        isA<ClaudeHaikuException>().having(
          (error) => error.toString(),
          'message',
          contains('Pi exited before answering'),
        ),
      ),
    );
  });

  test('sends pictures as Pi image content', () async {
    MockPiTransport? started;

    await askPi(
      'Describe the picture.',
      'What is shown?',
      images: [
        (
          name: 'shot.png',
          image: ImageAttachment(
            bytes: Uint8List.fromList([1, 2, 3]),
            mediaType: 'image/png',
          ),
        ),
      ],
      cwd: r'C:\work',
      transportFactory: (_) async {
        started = MockPiTransport();
        return started!;
      },
    );

    final prompt = started!.written.singleWhere(
      (message) => message['type'] == 'prompt',
    );
    expect(prompt['images'], [
      {'type': 'image', 'data': 'AQID', 'mimeType': 'image/png'},
    ]);
  });

  test('times a streamed Pi answer for model testing', () async {
    final answer = await timePiAnswer(
      'Do exactly as asked.',
      'Count.',
      model: 'pi-default',
      cwd: r'C:\work',
      transportFactory: (_) async => MockPiTransport(),
    );

    expect(answer, isA<ClaudeTimedAnswer>());
    expect(answer.text, contains('Pi is ready'));
    expect(answer.firstText, greaterThanOrEqualTo(Duration.zero));
    expect(answer.lastText, greaterThanOrEqualTo(answer.firstText));
    expect(answer.outputTokens, greaterThan(0));
  });

  test('cancelling a Pi answer aborts the turn', () async {
    final cancel = Completer<void>();
    MockPiTransport? started;
    final future = askPi(
      'Answer briefly.',
      'Take your time.',
      cancel: cancel.future,
      cwd: r'C:\work',
      transportFactory: (_) async {
        started = MockPiTransport();
        return started!;
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    cancel.complete();

    await expectLater(future, throwsA(isA<ClaudeHaikuCancelled>()));
    expect(
      started!.written.map((message) => message['type']),
      contains('abort'),
    );
  });
}

class _NoPromptTransport implements PiTransport {
  final inner = MockPiTransport();

  @override
  Stream<Map<String, Object?>> get messages => inner.messages;

  @override
  Future<void> get stopped => inner.stopped;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'prompt') {
      scheduleMicrotask(
        () => inner.emit({'type': 'baocode_process_exit', 'code': 1}),
      );
      return;
    }
    inner.write(message);
  }

  @override
  void close() => inner.close();
}
