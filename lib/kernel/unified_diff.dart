import 'package:bao_agent/bao_agent.dart' show diffLines;

import '../chat/chat_models.dart';

/// A decoded unified patch and its change counts.
typedef DecodedDiff = ({CodeDiffItem item, int added, int removed});

/// Decodes the standard unified patches produced by Pi's edit tool.
DecodedDiff? decodeUnifiedDiff(String path, String patch) {
  final lines = <DiffLine>[];
  var added = 0;
  var removed = 0;
  var oldLine = 1;
  var newLine = 1;
  var inHunk = false;
  final hunk = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
  for (final line in patch.split('\n')) {
    final match = hunk.firstMatch(line);
    if (match != null) {
      oldLine = int.parse(match.group(1)!);
      newLine = int.parse(match.group(2)!);
      inHunk = true;
      continue;
    }
    if (!inHunk || line.isEmpty) continue;
    final text = line.substring(1);
    switch (line[0]) {
      case '+':
        lines.add(DiffLine(DiffLineType.added, newLine++, text));
        added++;
      case '-':
        lines.add(DiffLine(DiffLineType.removed, oldLine++, text));
        removed++;
      case ' ':
        lines.add(DiffLine(DiffLineType.context, newLine++, text));
        oldLine++;
      case '\\':
        continue;
    }
  }
  if (added == 0 && removed == 0) return null;
  final slash = path.lastIndexOf(RegExp(r'[/\\]'));
  return (
    item: CodeDiffItem(
      fileName: slash < 0 ? path : path.substring(slash + 1),
      directory: slash < 0 ? '' : path.substring(0, slash),
      lines: lines,
    ),
    added: added,
    removed: removed,
  );
}

/// A whole-file diff for tools such as Pi's write, whose result carries no
/// patch. The review engine computes the precise diff; this is the chat card.
DecodedDiff wholeFileDiff(String path, String before, String after) {
  final lines = <DiffLine>[];
  var added = 0;
  var removed = 0;
  const maxLines = 2000;
  for (final hunk in diffLines(before, after)) {
    var oldLine = hunk.oldStart;
    var newLine = hunk.newStart;
    for (final line in hunk.lines) {
      final text = line.substring(1);
      switch (line[0]) {
        case '+':
          if (lines.length < maxLines) {
            lines.add(DiffLine(DiffLineType.added, newLine, text));
          }
          newLine++;
          added++;
        case '-':
          if (lines.length < maxLines) {
            lines.add(DiffLine(DiffLineType.removed, oldLine, text));
          }
          oldLine++;
          removed++;
        case ' ':
          if (lines.length < maxLines) {
            lines.add(DiffLine(DiffLineType.context, newLine, text));
          }
          newLine++;
          oldLine++;
      }
    }
  }
  final slash = path.lastIndexOf(RegExp(r'[/\\]'));
  return (
    item: CodeDiffItem(
      fileName: slash < 0 ? path : path.substring(slash + 1),
      directory: slash < 0 ? '' : path.substring(0, slash),
      lines: lines,
    ),
    added: added,
    removed: removed,
  );
}
