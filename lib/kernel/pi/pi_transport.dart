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
    this.additionalDirectories = const [],
    this.instructions = '',
    this.ownPrompt = false,
    this.tools,
    this.userServers = false,
    this.allowedTools = const [],
    this.approvesAll = false,
    this.planMode = false,
    this.persistSession = true,
  });

  final String cwd;

  /// Pi's native JSONL session file, when continuing a conversation.
  final String? sessionPath;

  /// Whether Pi keeps this run as a native session file. An app auxiliary
  /// job (a title, a commit message) is not a conversation: kept, it would
  /// be listed, resumable and titled after its prompt. Pi's `--no-session`
  /// keeps it in memory instead.
  final bool persistSession;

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

  /// Extra workspace folders made visible to Pi alongside [cwd].
  final List<String> additionalDirectories;

  /// Workspace instructions appended to Pi's prompt, or its whole prompt.
  final String instructions;

  /// Whether [instructions] replaces Pi's default system prompt.
  final bool ownPrompt;

  /// The workspace's built-in tool allowlist; null keeps Pi's defaults.
  final List<String>? tools;

  /// Whether a tool allowlist also keeps the user's own MCP servers.
  final bool userServers;

  /// Workspace tools that never require interactive approval.
  final List<String> allowedTools;

  /// Unattended workspace policy: approve every otherwise allowed tool.
  final bool approvesAll;

  /// Read-only planning: writes and other non-read-only tools are blocked.
  final bool planMode;

  final Future<ApprovalDecision?> Function(ApprovalRequest request)? onMcpAsk;

  /// Pi's CLI arguments for the session this launch opens: the one to
  /// continue ([sessionPath]), or none kept at all ([persistSession] off).
  List<String> get sessionArguments => [
    if (sessionPath case final session?) ...['--session', session],
    if (!persistSession) '--no-session',
  ];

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
    List<String>? additionalDirectories,
    String? instructions,
    bool? ownPrompt,
    List<String>? tools,
    bool? userServers,
    List<String>? allowedTools,
    bool? approvesAll,
    bool? planMode,
    bool? persistSession,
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
    additionalDirectories: additionalDirectories ?? this.additionalDirectories,
    instructions: instructions ?? this.instructions,
    ownPrompt: ownPrompt ?? this.ownPrompt,
    tools: tools ?? this.tools,
    userServers: userServers ?? this.userServers,
    allowedTools: allowedTools ?? this.allowedTools,
    approvesAll: approvesAll ?? this.approvesAll,
    planMode: planMode ?? this.planMode,
    persistSession: persistSession ?? this.persistSession,
  );
}

/// Claude tool names that have a direct Pi equivalent. Unknown names are
/// kept verbatim so extension and MCP tool rules continue to work.
String piToolName(String name) {
  final base = name.split('(').first.trim();
  return switch (base.toLowerCase()) {
    'read' || 'readfile' => 'read',
    'write' || 'writefile' => 'write',
    'edit' || 'editfile' || 'notebookedit' => 'edit',
    'bash' || 'shell' => 'bash',
    'powershell' => 'powershell',
    'glob' || 'find' => 'find',
    'grep' || 'search' => 'grep',
    'ls' || 'listdir' => 'ls',
    _ => base,
  };
}

bool _matchesTool(String pattern, String name) {
  final escaped = RegExp.escape(pattern).replaceAll(r'\*', '.*');
  return RegExp('^$escaped\$', caseSensitive: false).hasMatch(name);
}

/// The workspace rules BaoCode's permission extension enforces at runtime.
/// CLI tool selection hides disallowed tools from the model; this also covers
/// resumed sessions whose active tool set Pi restores from the session tree.
List<String> piAllowedTools(List<String> allowedTools) => [
  for (final raw in allowedTools)
    if (raw.trim().isNotEmpty) _piAllowedRule(raw.trim()),
];

String _piAllowedRule(String rule) {
  final open = rule.indexOf('(');
  if (open < 0 || !rule.endsWith(')')) return piToolName(rule);
  final base = piToolName(rule.substring(0, open));
  final args = rule.substring(open + 1, rule.length - 1).trim();
  return '$base($args)';
}

bool piToolAllowed(List<String> allowedTools, String tool) =>
    allowedTools.any((pattern) => _matchesTool(pattern, tool));

/// The effective Pi tool selection for a workspace, including BaoCode's
/// own MCP tools when this launch exposes them.
List<String>? piWorkspaceTools(PiLaunch launch) {
  final tools = launch.tools;
  if (tools == null) return null;
  return {
    for (final tool in tools)
      if (tool.trim().isNotEmpty) piToolName(tool),
    if (launch.exposeMcp) 'mcp__baocode__*',
  }.toList();
}

/// Pi CLI arguments shared by local processes and the SSH server.
List<String> piLaunchArguments(PiLaunch launch) {
  final args = <String>[
    '--mode',
    'rpc',
    ...launch.sessionArguments,
  ];
  final prompt = [
    if (launch.additionalDirectories.isNotEmpty)
      'Additional workspace directories:\n${launch.additionalDirectories.map((path) => '- $path').join('\n')}',
    if (launch.instructions.trim().isNotEmpty) launch.instructions.trim(),
  ].join('\n\n');
  if (prompt.isNotEmpty) {
    args.addAll([
      launch.ownPrompt ? '--system-prompt' : '--append-system-prompt',
      prompt,
    ]);
  }
  final selected = piWorkspaceTools(launch);
  if (selected != null) {
    if (selected.isEmpty) {
      args.add('--no-tools');
    } else {
      args.addAll(['--tools', selected.join(',')]);
      if (!launch.userServers && !launch.exposeMcp) {
        args.addAll(['--exclude-tools', 'mcp__*']);
      }
    }
  }
  return args;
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
