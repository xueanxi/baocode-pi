import 'dart:convert';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/pi/pi_history.dart';
import 'package:flutter_test/flutter_test.dart';

String _message(String id, String? parent, String role, String text) =>
    jsonEncode({
      'type': 'message',
      'id': id,
      'parentId': parent,
      'timestamp': '2026-01-01T00:00:00Z',
      'message': {
        'role': role,
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });

void main() {
  test('decodes only the authoritative leaf branch after a rewind', () {
    final lines = [
      _message('u1', null, 'user', 'first'),
      _message('u2', 'u1', 'user', 'abandoned'),
      _message('a2', 'u2', 'assistant', 'abandoned answer'),
      _message('u3', 'u1', 'user', 'replacement'),
    ];

    final records = decodePiHistoryBranch(lines, leafId: 'u3');

    expect(records.map((record) => record.id), ['u1', 'u3']);
    expect(
      records.map(
        (record) => switch (record.item) {
          UserMessageItem(:final text) => text,
          AssistantTextItem(:final text) => text,
          _ => '',
        },
      ),
      ['first', 'replacement'],
    );
    expect(decodePiHistory(lines).map((record) => record.id), [
      'u1',
      'u2',
      'a2:0',
      'u3',
    ]);
  });

  test('filters already decoded records by their source entry ids', () {
    final records = decodePiHistory([
      _message('u1', null, 'user', 'first'),
      _message('u2', 'u1', 'user', 'abandoned'),
      _message('a2', 'u2', 'assistant', 'abandoned answer'),
      _message('u3', 'u1', 'user', 'replacement'),
    ]);

    final filtered = piHistoryOnBranch(records, [
      {'type': 'message', 'id': 'u1'},
      {'type': 'message', 'id': 'u3'},
    ]);

    expect(filtered.map((record) => record.id), ['u1', 'u3']);
  });

  test('merges tool results and preserves failed status', () {
    String message(
      String id,
      String? parent,
      String role,
      List<Map<String, Object?>> content, {
      bool? isError,
      String? toolCallId,
    }) => jsonEncode({
      'type': 'message',
      'id': id,
      'parentId': parent,
      'message': {
        'role': role,
        'toolCallId': ?toolCallId,
        'isError': ?isError,
        'content': content,
      },
    });
    final lines = [
      message('a1', null, 'assistant', [
        {
          'type': 'toolCall',
          'id': 'read-1',
          'name': 'read',
          'arguments': {'path': 'ok.txt'},
        },
        {
          'type': 'toolCall',
          'id': 'bash-1',
          'name': 'bash',
          'arguments': {'command': 'false'},
        },
      ]),
      message('r1', 'a1', 'toolResult', [
        {'type': 'text', 'text': 'file contents'},
      ], toolCallId: 'read-1'),
      message(
        'r2',
        'r1',
        'toolResult',
        [
          {'type': 'text', 'text': 'command exited with 1'},
        ],
        toolCallId: 'bash-1',
        isError: true,
      ),
    ];

    final tools = decodePiHistory(lines)
        .map((record) => record.item)
        .whereType<ToolCallItem>()
        .toList();

    expect(tools, hasLength(2));
    expect(tools[0].callId, 'read-1');
    expect(tools[0].status, ToolStatus.succeeded);
    expect(tools[0].output, 'file contents');
    expect(tools[1].callId, 'bash-1');
    expect(tools[1].status, ToolStatus.failed);
    expect(tools[1].output, 'command exited with 1');
  });

  test('fails closed for a missing parent or cyclic branch', () {
    final lines = [
      _message('u1', null, 'user', 'first'),
      _message('u2', 'missing', 'user', 'orphan'),
    ];

    expect(decodePiHistoryBranch(lines, leafId: 'u2'), isEmpty);
    expect(
      decodePiHistoryBranch([
        ...lines,
        _message('u3', 'u3', 'user', 'cycle'),
      ], leafId: 'u3'),
      isEmpty,
    );
  });
}
