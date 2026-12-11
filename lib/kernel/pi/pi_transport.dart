import 'dart:async';

import '../extension_switches.dart';
import '../kernel_types.dart' show ApprovalDecision, ApprovalRequest;

/// How Pi approves tool calls. Pi deliberately leaves this policy to
/// extensions; BaoCode's small extension maps it to RPC confirmation requests.
enum PiPermissionMode {
  supervised,
  acceptEdits,
  fullAccess,

  /// Internal: one-shot app auxiliary jobs may only read and search.
  readOnly;

  String get launchValue => switch (this) {
    supervised => 'supervised',
    acceptEdits => 'accept-edits',
    fullAccess => 'full-access',
    readOnly => 'read-only',
  };

  static PiPermissionMode parse(Object? value) => switch (value) {
    'accept-edits' || 'acceptEdits' => acceptEdits,
    'full-access' || 'bypassPermissions' => fullAccess,
    _ => supervised,
  };
}

/// What the local Pi process needs to start one conversation.
class PiLaunch {
  const PiLaunch({
    required this.cwd,
    this.sessionPath,
    this.permissionMode = PiPermissionMode.supervised,
    this.mcpUrl,
    this.switches = ExtensionSwitches.none,
    this.onMcpAsk,
    this.mcpSession = '',
    this.exposeMcp = true,
    this.readablePaths = const [],
  });

  final String cwd;

  /// Pi's native JSONL session file, when continuing a conversation.
  final String? sessionPath;

  final PiPermissionMode permissionMode;

  /// BaoCode's in-app MCP tools, when offered to this Pi session.
  final String? mcpUrl;

  /// Customize switches enforced by BaoCode's Pi extension.
  final ExtensionSwitches switches;

  /// Identifies this launch's MCP approval route, local or remote.
  final String mcpSession;

  /// One-shot auxiliary prompts must not gain interactive app tools.
  final bool exposeMcp;

  /// Folders a read-only auxiliary task may inspect; empty means no tools.
  final List<String> readablePaths;

  final Future<ApprovalDecision?> Function(ApprovalRequest request)? onMcpAsk;

  PiLaunch copyWith({
    String? cwd,
    String? sessionPath,
    PiPermissionMode? permissionMode,
    String? mcpUrl,
    ExtensionSwitches? switches,
    Future<ApprovalDecision?> Function(ApprovalRequest request)? onMcpAsk,
    String? mcpSession,
    bool? exposeMcp,
    List<String>? readablePaths,
  }) => PiLaunch(
    cwd: cwd ?? this.cwd,
    sessionPath: sessionPath ?? this.sessionPath,
    permissionMode: permissionMode ?? this.permissionMode,
    mcpUrl: mcpUrl ?? this.mcpUrl,
    switches: switches ?? this.switches,
    mcpSession: mcpSession ?? this.mcpSession,
    onMcpAsk: onMcpAsk ?? this.onMcpAsk,
    exposeMcp: exposeMcp ?? this.exposeMcp,
    readablePaths: readablePaths ?? this.readablePaths,
  );
}

/// Pi's side of the adapter: JSON lines over the RPC process's stdio.
abstract interface class PiTransport {
  Stream<Map<String, Object?>> get messages;
  void write(Map<String, Object?> message);
  Future<void> get stopped;
  void close();
}

typedef PiTransportFactory = Future<PiTransport> Function(PiLaunch launch);

/// Host-file operations used by BaoCode-managed Pi background tasks. Kept
/// separate from the RPC transport so local and SSH processes share the
/// same task lifecycle code.
abstract interface class PiTaskHost {
  Future<String?> readTextFile(String path);
  Future<void> writeTextFile(String path, String text);

  /// Reads at most [maxBytes] from [offset], with the next byte offset.
  /// Used for task logs so a growing file is not transferred in full.
  Future<({String text, int nextOffset})> readTextRange(
    String path,
    int offset,
    int maxBytes,
  );
}
