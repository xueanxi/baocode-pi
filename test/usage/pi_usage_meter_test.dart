import 'package:baocode/usage/pi_usage_meter.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late List<UsageCall> calls;
  late Map<Object, UsageCall Function()> underway;
  late PiUsageMeter meter;

  setUp(() {
    now = DateTime(2026, 11, 30, 12);
    calls = [];
    underway = {};
    meter = PiUsageMeter(
      record: calls.add,
      session: () => 'session-1',
      model: () => 'fallback/model',
      underway: (key, progress) {
        if (progress == null) {
          underway.remove(key);
        } else {
          underway[key] = progress;
        }
      },
      clock: () => now,
    );
  });

  test('keeps each Pi request with its cache tokens and reported cost', () {
    meter.start({
      'role': 'assistant',
      'provider': 'openai',
      'model': 'gpt-5',
      'api': 'openai-responses',
      'usage': {'input': 10, 'output': 0, 'totalTokens': 10},
    });
    expect(underway, hasLength(1));

    now = now.add(const Duration(seconds: 1));
    meter.update(
      {
        'usage': {
          'input': 10,
          'output': 4,
          'cacheRead': 20,
          'cacheWrite': 30,
          'totalTokens': 64,
          'cost': {'total': 0.0123},
        },
      },
      {'type': 'text_delta', 'delta': 'hello'},
    );
    final live = underway.values.single();
    expect(
      (live.input, live.output, live.cacheRead, live.cacheWrite),
      (10, 4, 20, 30),
    );
    expect(live.firstToken, const Duration(seconds: 1));

    now = now.add(const Duration(seconds: 2));
    meter.end({
      'role': 'assistant',
      'stopReason': 'stop',
      'usage': {
        'input': 10,
        'output': 4,
        'cacheRead': 20,
        'cacheWrite': 30,
        'reasoning': 2,
        'totalTokens': 64,
        'cost': {'total': 0.0123},
      },
    });

    expect(underway, isEmpty);
    final call = calls.single;
    expect(
      (call.provider, call.providerName, call.protocol, call.model),
      ('openai', 'Pi · openai', 'openai-responses', 'gpt-5'),
    );
    expect(
      (call.input, call.output, call.cacheRead, call.cacheWrite),
      (10, 4, 20, 30),
    );
    expect(call.total, 64);
    expect(call.reasoning, 2);
    expect(call.reportedCostUsd, 0.0123);
    expect(call.duration, const Duration(seconds: 3));
    expect(call.firstToken, const Duration(seconds: 1));
    expect(call.session, 'session-1');
  });

  test('a message_end without a start uses the selected Pi model', () {
    meter.end({
      'role': 'assistant',
      'stopReason': 'stop',
      'usage': {'input': 2, 'output': 3, 'totalTokens': 5},
    });
    final call = calls.single;
    expect((call.provider, call.model), ('fallback', 'model'));
    expect(call.reportedCostUsd, isNull);
  });

  test('a zero Pi cost is unknown so BaoCode prices still apply', () {
    meter.end({
      'role': 'assistant',
      'stopReason': 'stop',
      'usage': {
        'input': 2,
        'output': 3,
        'totalTokens': 5,
        'cost': {'total': 0},
      },
    });
    expect(calls.single.reportedCostUsd, isNull);
  });

  test('an interrupted open request is kept as cancelled', () {
    meter.start({
      'role': 'assistant',
      'usage': {'input': 2, 'output': 1, 'totalTokens': 3},
    });
    now = now.add(const Duration(seconds: 4));
    meter.close();
    expect(underway, isEmpty);
    expect(calls.single.cancelled, isTrue);
    expect(calls.single.duration, const Duration(seconds: 4));
    meter.close();
    expect(calls, hasLength(1));
    meter.end({
      'role': 'assistant',
      'stopReason': 'aborted',
      'usage': {'input': 2, 'output': 1, 'totalTokens': 3},
    });
    expect(calls, hasLength(1));
  });

  test('closing an empty request does not add a cancelled noise call', () {
    meter.start({'role': 'assistant'});
    meter.close();
    expect(calls, isEmpty);
    expect(underway, isEmpty);
  });

  test('a Pi error is a failed call even without an error message', () {
    meter.start({'role': 'assistant'});
    meter.end({
      'role': 'assistant',
      'stopReason': 'error',
      'usage': {'input': 0, 'output': 0, 'totalTokens': 0},
    });
    expect(calls.single.failed, isTrue);
    expect(calls.single.status, 500);
  });
}
