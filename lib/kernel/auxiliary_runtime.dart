import '../chat/chat_models.dart' show ImageAttachment;
import 'claude_code/claude_haiku.dart';
import 'current_kernel.dart';
import 'extension_switches.dart';
import 'pi/pi_auxiliary.dart';

/// Asks the kernel selected for new conversations to do a small app-level
/// job. Pi uses its own models, credentials and tools; Claude Code keeps the
/// existing auxiliary provider resolution and remote behavior.
Future<String> askAuxiliary(
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  bool exact = false,
  String? location,
  String? cwd,
  List<({String name, ImageAttachment image})> images = const [],
  ClaudeHaikuTools? tools,
  String? session,
  String? kernelId,
  PiAuxiliaryTransportFactory? piTransport,
}) {
  if ((kernelId ?? CurrentKernel.id) != 'pi') {
    return askClaudeHaiku(
      system,
      prompt,
      cancel: cancel,
      model: model,
      exact: exact,
      location: location,
      images: images,
      tools: tools,
      session: session,
    );
  }
  final readable =
      tools?.readable.where((path) => path.trim().isNotEmpty) ?? const [];
  final piPrompt = readable.isEmpty
      ? prompt
      : '$prompt\n\nUse read-only tools to inspect these additional folders '
            'when needed: ${readable.join(', ')}. Do not modify any files.';
  return askPi(
    system,
    piPrompt,
    cancel: cancel,
    model: _piModel(model),
    session: session,
    cwd: cwd ?? tools?.directory ?? location ?? '.',
    images: images,
    transportFactory: piTransport,
    switches: ExtensionSwitches.current(),
    allowModelFallback: true,
    readablePaths: [?tools?.directory, ...?tools?.readable],
  );
}

String? _piModel(String? model) {
  final value = model?.trim();
  if (value == null || value.isEmpty || value == 'claude-code') return null;
  return value.startsWith('@') ? value.substring(1) : value;
}
