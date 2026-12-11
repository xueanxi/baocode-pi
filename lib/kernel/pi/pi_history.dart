import 'dart:convert';
import 'dart:typed_data';

import '../../chat/chat_models.dart';

/// One item decoded from Pi's native session JSONL.
typedef PiHistoryRecord = ({String id, ChatItem item});

String? _text(Object? content) {
  if (content is String) return content;
  if (content is! List) return null;
  final parts = <String>[];
  for (final part in content) {
    if (part is Map && part['type'] == 'text' && part['text'] is String) {
      parts.add(part['text'] as String);
    }
  }
  return parts.isEmpty ? null : parts.join('\n');
}

List<ImageAttachment> _images(Object? content, String id) => [
  if (content is List)
    for (final (index, part) in content.indexed)
      if (part is Map &&
          part['type'] == 'image' &&
          part['data'] is String &&
          part['mimeType'] is String)
        ImageAttachment(
          bytes: Uint8List.fromList(base64Decode(part['data'] as String)),
          mediaType: part['mimeType'] as String,
          name: '$id-image-$index',
        ),
];

/// Decodes the user-visible messages in Pi's append-only session format.
/// Tool results stay inside their tool cards; state entries are not messages.
List<PiHistoryRecord> decodePiHistory(Iterable<String> lines) {
  final records = <PiHistoryRecord>[];
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is! Map || decoded['type'] != 'message') continue;
    final message = decoded['message'];
    if (message is! Map) continue;
    final id = decoded['id'] as String? ?? 'pi-${records.length}';
    final timestamp = DateTime.tryParse('${decoded['timestamp']}');
    switch (message['role']) {
      case 'user':
        final text = _text(message['content']);
        records.add((
          id: id,
          item: UserMessageItem(
            text: text ?? '',
            images: _images(message['content'], id),
            sentAt: timestamp,
          ),
        ));
      case 'assistant':
        final content = message['content'];
        if (content is! List) continue;
        for (final (index, part) in content.indexed) {
          if (part is! Map) continue;
          final itemId = '$id:$index';
          switch (part['type']) {
            case 'text':
              records.add((
                id: itemId,
                item: AssistantTextItem(
                  '${part['text'] ?? ''}',
                  at: timestamp,
                  finalReply: true,
                ),
              ));
            case 'thinking':
              records.add((
                id: itemId,
                item: ThinkingItem(
                  text: '${part['thinking'] ?? ''}',
                  tokens: 0,
                  seconds: 1,
                  startedAt: timestamp,
                ),
              ));
            case 'toolCall':
              final args = part['arguments'];
              records.add((
                id: itemId,
                item: ToolCallItem(
                  kind: piToolKind('${part['name']}'),
                  target: piToolTarget('${part['name']}', args),
                  tool: '${part['name']}',
                  callId: '${part['id']}',
                  input: args is Map ? args.cast<String, Object?>() : const {},
                  status: ToolStatus.succeeded,
                ),
              ));
          }
        }
    }
  }
  return records;
}

ToolKind piToolKind(String name) => switch (name) {
  'read' => ToolKind.read,
  'grep' || 'find' => ToolKind.grep,
  'ls' => ToolKind.listDir,
  'edit' || 'write' => ToolKind.edit,
  'bash' || 'powershell' => ToolKind.command,
  _ => name.startsWith('mcp__') ? ToolKind.mcp : ToolKind.other,
};

String piToolTarget(String name, Object? args) {
  if (args is Map) {
    for (final key in ['path', 'file_path', 'command', 'pattern', 'query']) {
      final value = args[key];
      if (value is String && value.isNotEmpty) return value;
    }
  }
  return name;
}
