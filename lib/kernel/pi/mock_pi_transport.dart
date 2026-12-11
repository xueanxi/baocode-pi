import 'dart:async';
import 'dart:convert';

import '../mock/mock_script.dart';
import 'pi_transport.dart';

/// A small Pi RPC stand-in for tests and the scripted kernel picker.
class MockPiTransport implements PiTransport, PiTaskHost {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast(sync: true);
  final List<Map<String, Object?>> written = [];
  final Map<String, String> files = {};
  Object? _run;
  bool _closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  /// Lets transport-level tests inject unsolicited Pi events.
  void emit(Map<String, Object?> message) => _emit(message);

  void _emit(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add(message);
  }

  void _respond(Object? id, String type, Map<String, Object?> data) => _emit({
    'id': id,
    'type': 'response',
    'command': type,
    'success': true,
    'data': data,
  });

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    final id = message['id'];
    final type = message['type'] as String;
    switch (type) {
      case 'get_state':
        _respond(id, type, {
          'sessionId': 'pi-mock-session',
          'sessionFile': '/tmp/pi-mock.jsonl',
          'model': {
            'provider': 'mock',
            'id': 'pi-default',
            'name': 'Pi Default',
            'contextWindow': 200000,
          },
          'thinkingLevel': 'off',
          'isStreaming': _run != null,
        });
      case 'get_available_models':
        _respond(id, type, {
          'models': [
            {
              'provider': 'mock',
              'id': 'pi-default',
              'name': 'Pi Default',
              'contextWindow': 200000,
            },
          ],
        });
      case 'get_available_thinking_levels':
        _respond(id, type, {
          'levels': ['off', 'low', 'medium', 'high'],
        });
      case 'get_commands':
        _respond(id, type, {'commands': const []});
      case 'set_model':
        _respond(id, type, {
          'provider': 'mock',
          'id': message['modelId'],
          'contextWindow': 200000,
        });
      case 'set_thinking_level':
        _respond(id, type, {});
      case 'prompt':
        final run = Object();
        _run = run;
        _respond(id, type, {'disposition': 'started'});
        unawaited(_script(run, '${message['message']}'));
      case 'abort':
        _respond(id, type, {});
        _run = null;
      case 'extension_ui_response':
        return;
    }
  }

  Future<bool> _wait(Object run, int milliseconds) async {
    await Future<void>.delayed(Duration(milliseconds: milliseconds));
    return identical(_run, run) && !_closed;
  }

  Future<void> _script(Object run, String prompt) async {
    const text =
        'Pi is ready. I can inspect and edit this project using my own tools, models, skills and extensions.';
    _emit({'type': 'agent_start'});
    _emit({
      'type': 'message_start',
      'message': {'role': 'assistant', 'content': []},
    });
    for (var start = 0; start < text.length;) {
      final end = (start + 8).clamp(0, text.length);
      if (!await _wait(run, MockScript.textChunkMs)) return;
      _emit({
        'type': 'message_update',
        'message': {'role': 'assistant', 'content': []},
        'assistantMessageEvent': {
          'type': start == 0 ? 'text_start' : 'text_delta',
          'contentIndex': 0,
          if (start > 0) 'delta': text.substring(start, end),
        },
      });
      start = end;
    }
    _emit({
      'type': 'message_update',
      'message': {'role': 'assistant', 'content': []},
      'assistantMessageEvent': {
        'type': 'text_end',
        'contentIndex': 0,
        'content': text,
      },
    });
    final usage = {
      'input': 12,
      'output': text.length,
      'totalTokens': 12 + text.length,
      'cost': {'total': 0.0},
    };
    _emit({
      'type': 'message_end',
      'message': {
        'role': 'assistant',
        'content': [],
        'stopReason': 'stop',
        'usage': usage,
      },
    });
    _emit({'type': 'agent_end', 'messages': const []});
    _emit({'type': 'agent_settled'});
    if (identical(_run, run)) _run = null;
  }

  @override
  Future<String?> readTextFile(String path) async => files[path];

  @override
  Future<({String text, int nextOffset})> readTextRange(
    String path,
    int offset,
    int maxBytes,
  ) async {
    final bytes = utf8.encode(files[path] ?? '');
    if (offset >= bytes.length) return (text: '', nextOffset: offset);
    final end = (offset + maxBytes).clamp(offset, bytes.length);
    return (
      text: utf8.decode(bytes.sublist(offset, end), allowMalformed: true),
      nextOffset: end,
    );
  }

  @override
  Future<void> writeTextFile(String path, String text) async =>
      files[path] = text;

  @override
  Future<void> get stopped => _out.done;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _run = null;
    unawaited(_out.close());
  }
}
