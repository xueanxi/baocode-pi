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

List<Map<String, Object?>> _decodePiEntries(Iterable<String> lines) {
  final entries = <Map<String, Object?>>[];
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    try {
      final value = jsonDecode(line);
      if (value is Map) entries.add(value.cast<String, Object?>());
    } on FormatException {
      // A process may be appending the final line.
    }
  }
  return entries;
}

/// The entries on the active branch, from root to [leafId]. Pi's JSONL is
/// append-only, so the final line is not necessarily the current leaf.
List<Map<String, Object?>> piActiveBranch(
  Iterable<Map<String, Object?>> entries, {
  required String? leafId,
}) {
  if (leafId == null) return const [];
  final byId = <String, Map<String, Object?>>{
    for (final entry in entries)
      if (entry['id'] is String) entry['id'] as String: entry,
  };
  final branch = <Map<String, Object?>>[];
  final seen = <String>{};
  String? current = leafId;
  while (current != null && seen.add(current)) {
    final entry = byId[current];
    if (entry == null) return const [];
    branch.add(entry);
    final parent = entry['parentId'];
    current = parent is String ? parent : null;
  }
  if (current != null) return const [];
  return branch.reversed.toList(growable: false);
}

/// Decodes only the active branch of Pi's append-only session format.
List<PiHistoryRecord> decodePiHistoryBranch(
  Iterable<String> lines, {
  required String? leafId,
}) => decodePiHistory([
  for (final entry in piActiveBranch(_decodePiEntries(lines), leafId: leafId))
    jsonEncode(entry),
]);

/// Keeps decoded records whose source entry is on [branch]. Assistant content
/// parts use `<entry-id>:<part-index>` ids; user messages use the entry id.
List<PiHistoryRecord> piHistoryOnBranch(
  Iterable<PiHistoryRecord> records,
  Iterable<Map<String, Object?>> branch,
) {
  final ids = <String>{
    for (final entry in branch)
      if (entry['type'] == 'message' && entry['id'] is String)
        entry['id'] as String,
  };
  return [
    for (final record in records)
      if (ids.contains(record.id) ||
          ids.any((id) => record.id.startsWith('$id:')))
        record,
  ];
}

/// Decodes the user-visible messages in Pi's append-only session format.
/// Tool results stay inside their tool cards; state entries are not messages.
List<PiHistoryRecord> decodePiHistory(Iterable<String> lines) {
  final records = <PiHistoryRecord>[];
  final toolCalls = <String, int>{};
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
              final callId = '${part['id']}';
              toolCalls[callId] = records.length;
              records.add((
                id: itemId,
                item: ToolCallItem(
                  kind: piToolKind('${part['name']}'),
                  target: piToolTarget('${part['name']}', args),
                  tool: '${part['name']}',
                  callId: callId,
                  input: args is Map ? args.cast<String, Object?>() : const {},
                  status: ToolStatus.succeeded,
                ),
              ));
          }
        }
      case 'toolResult':
        final index = toolCalls['${message['toolCallId']}'];
        if (index == null || index >= records.length) continue;
        final item = records[index].item;
        if (item is! ToolCallItem) continue;
        records[index] = (
          id: records[index].id,
          item: ToolCallItem(
            kind: item.kind,
            target: item.target,
            tool: item.tool,
            callId: item.callId,
            input: item.input,
            status: message['isError'] == true
                ? ToolStatus.failed
                : ToolStatus.succeeded,
            output: _text(message['content']),
          ),
        );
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
  'subagent' || 'task' || 'agent' => ToolKind.agent,
  _ => name.startsWith('mcp__') ? ToolKind.mcp : ToolKind.other,
};

String piToolTarget(String name, Object? args) {
  if (args is Map) {
    for (final key in [
      'path',
      'file_path',
      'command',
      'pattern',
      'query',
      'task',
      'description',
    ]) {
      final value = args[key];
      if (value is String && value.isNotEmpty) return value;
    }
  }
  return name;
}
