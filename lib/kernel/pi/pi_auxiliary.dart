import 'dart:async';
import 'dart:convert';

import '../../chat/chat_models.dart' show ImageAttachment;
import '../../usage/pi_usage_meter.dart';
import '../../usage/usage_ledger.dart';
import '../../usage/usage_record.dart';
import '../extension_switches.dart';

import '../../remote/remote_pi.dart';
import '../claude_code/claude_haiku.dart';
import 'pi_transport.dart';

/// Starts a Pi RPC process for a one-shot auxiliary request.
typedef PiAuxiliaryTransportFactory = Future<PiTransport> Function(
  PiLaunch launch,
);

/// Asks Pi one question without keeping a BaoCode conversation. Pi owns the
/// model, credentials and tools; [model] may be a Pi model id or
/// `provider/id`. Completing [cancel] aborts the turn.
Future<String> askPi(
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  String? session,
  String? cwd,
  List<({String name, ImageAttachment image})> images = const [],
  PiAuxiliaryTransportFactory? transportFactory,
  List<String> readablePaths = const [],
  ExtensionSwitches switches = ExtensionSwitches.none,
  bool allowModelFallback = false,
  Duration timeout = const Duration(minutes: 3),
}) async {
  final result = await _runPi(
    system,
    prompt,
    cancel: cancel,
    model: model,
    session: session,
    cwd: cwd,
    images: images,
    transportFactory: transportFactory,
    readablePaths: readablePaths,
    switches: switches,
    allowModelFallback: allowModelFallback,
    timeout: timeout,
  );
  return result.text;
}

/// As [askPi], with the streamed answer timed for Settings → Models.
Future<ClaudeTimedAnswer> timePiAnswer(
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  String? session,
  String? cwd,
  List<({String name, ImageAttachment image})> images = const [],
  PiAuxiliaryTransportFactory? transportFactory,
  List<String> readablePaths = const [],
  ExtensionSwitches switches = ExtensionSwitches.none,
  bool allowModelFallback = false,
  Duration timeout = const Duration(minutes: 3),
}) async {
  final result = await _runPi(
    system,
    prompt,
    cancel: cancel,
    model: model,
    session: session,
    cwd: cwd,
    images: images,
    transportFactory: transportFactory,
    readablePaths: readablePaths,
    switches: switches,
    allowModelFallback: allowModelFallback,
    timeout: timeout,
  );
  return ClaudeTimedAnswer(
    result.text,
    firstText: result.firstText,
    lastText: result.lastText,
    outputTokens: result.outputTokens,
  );
}

class _PiAnswer {
  const _PiAnswer(
    this.text, {
    required this.firstText,
    required this.lastText,
    this.outputTokens,
  });

  final String text;
  final Duration firstText;
  final Duration lastText;
  final int? outputTokens;
}

Future<_PiAnswer> _runPi(
  String system,
  String prompt, {
  required Future<void>? cancel,
  required String? model,
  required String? session,
  required String? cwd,
  required List<({String name, ImageAttachment image})> images,
  required PiAuxiliaryTransportFactory? transportFactory,
  required List<String> readablePaths,
  required ExtensionSwitches switches,
  required bool allowModelFallback,
  required Duration timeout,
}) async {
  final start = transportFactory ?? startPi;
  final transport = await start(
    PiLaunch(
      cwd: cwd ?? '.',
      permissionMode: PiPermissionMode.readOnly,
      exposeMcp: false,
      readablePaths: readablePaths,
      // One question and its answer, not a conversation: kept as Pi's
      // native session, it would show up in the project's conversations
      // (titled after this prompt) beside the one the user is in.
      persistSession: false,
      switches: switches,
    ),
  );
  final requests = <int, Completer<Map<String, Object?>>>{};
  final done = Completer<_PiAnswer>();
  String? effectiveModel = model;
  final usage = PiUsageMeter(
    record: (call) => UsageLedger.current.record(call),
    session: () => session,
    model: () => effectiveModel,
    requestClass: UsageClass.auxiliary,
  );
  final text = StringBuffer();
  final clock = Stopwatch()..start();
  Duration? firstText;
  Duration? lastText;
  int? outputTokens;
  var nextId = 1;
  var cancelled = false;
  var closed = false;

  void finish(Object error, [StackTrace? stack]) {
    if (done.isCompleted) return;
    if (error is _PiAnswer) {
      done.complete(error);
    } else {
      done.completeError(error, stack ?? StackTrace.current);
    }
  }

  Future<Map<String, Object?>> request(
    String command, [
    Map<String, Object?> data = const {},
  ]) {
    final id = nextId++;
    final reply = Completer<Map<String, Object?>>();
    requests[id] = reply;
    transport.write({'id': id, 'type': command, ...data});
    return reply.future;
  }

  final subscription = transport.messages.listen(
    (message) {
      if (message['type'] == 'message_start') {
        final value = message['message'];
        if (value is Map && value['role'] == 'assistant') {
          usage.start(value.cast<String, Object?>());
        }
      }
      if (message['type'] == 'response') {
        final id = message['id'];
        if (id is int) {
          final reply = requests.remove(id);
          if (reply == null || reply.isCompleted) return;
          if (message['success'] == false) {
            reply.completeError(
              ClaudeHaikuException('${message['error'] ?? message}'),
            );
          } else {
            reply.complete(
              (message['data'] as Map?)?.cast<String, Object?>() ?? const {},
            );
          }
        }
        return;
      }
      if (message['type'] == 'extension_error') {
        finish(
          ClaudeHaikuException(
            'Pi extension failed to load: ${message['error'] ?? 'unknown error'}',
          ),
        );
        return;
      }
      if (message['type'] == 'baocode_process_exit') {
        finish(
          ClaudeHaikuException(
            'Pi exited before answering (${message['code']}): ${message['detail'] ?? ''}',
          ),
        );
        return;
      }
      if (message['type'] == 'agent_settled') {
        usage.close();
        final answer = text.toString().trim();
        if (answer.isEmpty) {
          finish(const ClaudeHaikuException('Pi returned no answer.'));
        } else {
          finish(
            _PiAnswer(
              answer,
              firstText: firstText ?? clock.elapsed,
              lastText: lastText ?? clock.elapsed,
              outputTokens: outputTokens,
            ),
          );
        }
        return;
      }
      if (message['type'] == 'message_update') {
        final event = message['assistantMessageEvent'];
        usage.update(
          message,
          event is Map ? event.cast<String, Object?>() : const {},
        );
        if (event is Map) {
          if (event['type'] == 'text_start') {
            firstText ??= clock.elapsed;
          }
          if (event['type'] == 'text_delta') {
            final delta = event['delta'];
            if (delta is String && delta.isNotEmpty) {
              firstText ??= clock.elapsed;
              lastText = clock.elapsed;
              text.write(delta);
            }
          }
          if (event['type'] == 'text_end') {
            final content = event['content'];
            if (content is String) {
              text
                ..clear()
                ..write(content);
              firstText ??= clock.elapsed;
              lastText = clock.elapsed;
            }
          }
        }
        return;
      }
      if (message['type'] == 'message_end') {
        final value = message['message'];
        if (value is Map) {
          usage.end(value.cast<String, Object?>());
          final usageValue = value['usage'];
          if (usageValue is Map) {
            final count = usageValue['output'];
            if (count is int) outputTokens = count;
          }
          final content = value['content'];
          if (content is List && text.isEmpty) {
            for (final part in content) {
              if (part is Map && part['type'] == 'text') {
                final value = part['text'];
                if (value is String) text.write(value);
              }
            }
          }
        }
      }
    },
    onError: (Object error, StackTrace stack) => finish(error, stack),
    onDone: () {
      if (!done.isCompleted) {
        finish(const ClaudeHaikuException('Pi closed before answering.'));
      }
    },
  );

  unawaited(
    cancel?.then((_) {
      cancelled = true;
      if (!done.isCompleted) {
        transport.write({'id': nextId++, 'type': 'abort'});
        finish(const ClaudeHaikuCancelled());
      }
    }),
  );
  final timer = Timer(timeout, () {
    if (!done.isCompleted) {
      transport.write({'id': nextId++, 'type': 'abort'});
      finish(const ClaudeHaikuException('Pi auxiliary request timed out.'));
    }
  });

  try {
    if (cancelled) throw const ClaudeHaikuCancelled();
    if (model != null && model.isNotEmpty) {
      final modelsReply = request('get_available_models');
      await Future.any([modelsReply, done.future]);
      final available = await modelsReply;
      final models = available['models'];
      Map<String, Object?>? selected;
      if (models is List) {
        for (final value in models) {
          if (value is! Map) continue;
          final candidate = value.cast<String, Object?>();
          final provider = candidate['provider'];
          final id = candidate['id'];
          if (id == model || '$provider/$id' == model) {
            selected = candidate;
            break;
          }
        }
      }
      if (selected == null) {
        if (!allowModelFallback) {
          throw ClaudeHaikuException('Pi does not offer model "$model".');
        }
      } else {
        effectiveModel = '${selected['provider']}/${selected['id']}';
        await Future.any([
          request('set_model', {
            'provider': selected['provider'],
            'modelId': selected['id'],
          }),
          done.future,
        ]);
      }
    }
    final stateReply = request('get_state');
    await Future.any([stateReply, done.future]);
    final state = await stateReply;
    final current = state['model'];
    if (current is Map &&
        current['provider'] is String &&
        current['id'] is String) {
      effectiveModel = '${current['provider']}/${current['id']}';
    }
    final names = [for (final image in images) '[Picture: ${image.name}]']
        .join('\n');
    final message = [system, if (names.isNotEmpty) names, prompt].join('\n\n');
    await Future.any([
      request('prompt', {
        'message': message,
        if (images.isNotEmpty)
          'images': [
            for (final image in images)
              {
                'type': 'image',
                'data': base64Encode(image.image.bytes),
                'mimeType': image.image.mediaType,
              },
          ],
      }),
      done.future,
    ]);
    return await done.future;
  } finally {
    timer.cancel();
    usage.close();
    if (!closed) {
      closed = true;
      for (final reply in requests.values) {
        if (!reply.isCompleted) {
          reply.completeError(const ClaudeHaikuCancelled());
        }
      }
      requests.clear();
      transport.close();
    }
    await subscription.cancel();
  }
}
