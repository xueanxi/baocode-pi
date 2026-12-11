import '../util/cancel.dart';

/// One request to the Messages API: its body, the beta features it needs
/// (`anthropic-beta`), and the headers that say what it is for
/// ([requestHints]).
class ModelRequest {
  const ModelRequest(
    this.body, {
    this.betas = const [],
    this.headers = const {},
  });

  final Map<String, Object?> body;
  final List<String> betas;
  final Map<String, String> headers;

  String get model => body['model'] as String? ?? '';

  ModelRequest copyWith({
    Map<String, Object?>? body,
    List<String>? betas,
    Map<String, String>? headers,
  }) => ModelRequest(
    body ?? this.body,
    betas: betas ?? this.betas,
    headers: headers ?? this.headers,
  );
}

/// The variable that says a session's requests go to Claude's own upstream:
/// BaoCode sets it for an upstream that speaks Anthropic's Messages protocol
/// (`lib/models/launch_environment.dart`), and not for Pi's or any other
/// upstream's. Set empty (not left out) for those, so a value of the user's
/// own environment never stands.
const claudeIdentityVariable = 'BAOCODE_CLAUDE_IDENTITY';

/// Whether [environment] says the session is on Claude's own upstream, whose
/// requests go as Claude Code's; never for one that is not (a Pi session's,
/// an OpenAI-compatible gateway's).
bool isClaudeSession(Map<String, String> environment) {
  final explicit = environment[claudeIdentityVariable];
  if (explicit != null) {
    return explicit.isNotEmpty && explicit != '0' && explicit != 'false';
  }
  // Direct built-in-core users keep Anthropic's default behavior. A custom
  // endpoint is not assumed to be Claude's unless the app explicitly opts in.
  final baseUrl = environment['ANTHROPIC_BASE_URL'];
  if (baseUrl == null || baseUrl.trim().isEmpty) return true;
  return Uri.tryParse(baseUrl)?.host.toLowerCase() == 'api.anthropic.com';
}

/// Whether [environment] asks for [requestHints]' `x-claude-code-request-class`
/// and `x-claude-code-agent-type` (`CLAUDE_CODE_GATEWAY_HINT_HEADERS`, which
/// BaoCode's model proxy sets to keep the calls).
bool _asksForHints(Map<String, String> environment) =>
    switch (environment['CLAUDE_CODE_GATEWAY_HINT_HEADERS']) {
      final hints? when hints.isNotEmpty && hints != '0' && hints != 'false' =>
        true,
      _ => false,
    };

/// The headers that tell a gateway what a request is for, as the CLI sends
/// them: a subagent's id on a session of Claude's own upstream ([isClaudeSession]:
/// the only one it is Claude Code's request to); what it is for (`main`,
/// `subagent`, `compaction`, `auxiliary`) and the subagent's kind where
/// [environment] asks for them (`CLAUDE_CODE_GATEWAY_HINT_HEADERS`).
///
/// What the proxy asks for is sent to it alone: it takes those headers and
/// passes them on to no upstream (`lib/usage`'s `hintsOnly`), so an upstream
/// that is not Claude's is told nothing of Claude Code.
Map<String, String> requestHints(
  Map<String, String> environment, {
  required String requestClass,
  String? agentId,
  String? agentType,
}) {
  final on = _asksForHints(environment);
  return {
    if (isClaudeSession(environment)) 'x-claude-code-agent-id': ?agentId,
    if (on) 'x-claude-code-request-class': requestClass,
    if (on) 'x-claude-code-agent-type': ?agentType,
  };
}

/// A request is about to be sent again after it failed.
class RetryInfo {
  const RetryInfo({
    required this.attempt,
    required this.maxRetries,
    required this.delay,
    this.status,
    this.message,
  });

  final int attempt;
  final int maxRetries;
  final Duration delay;
  final int? status;
  final String? message;
}

/// A request the API refused, or that could not reach it.
class ApiError implements Exception {
  const ApiError(
    this.message, {
    this.status,
    this.type,
    this.retryable = false,
    this.retryAfter,
    this.requestId,
  });

  final String message;
  final int? status;

  /// The API's own name for it: `overloaded_error`,
  /// `invalid_request_error`, …
  final String? type;
  final bool retryable;
  final Duration? retryAfter;
  final String? requestId;

  /// Whether the request is too long for the model's context: as a 400, or
  /// in the stream (an OpenAI Responses upstream's `response.failed`).
  bool get promptTooLong =>
      (status == 400 || (status == null && type == 'invalid_request_error')) &&
      (message.contains('prompt is too long') ||
          message.contains('too many tokens') ||
          message.contains('context length') ||
          message.contains('context window'));

  /// Whether the key is missing, wrong or not allowed.
  bool get authentication =>
      status == 401 ||
      status == 403 ||
      type == 'authentication_error' ||
      type == 'permission_error';

  @override
  String toString() =>
      ['API Error', if (status != null) ' $status', ': $message'].join();
}

/// Where requests to the model go: the API, or a stand-in under test.
abstract interface class ModelClient {
  /// The events of [request]'s streamed answer, as the API sends them
  /// (`message_start`, `content_block_delta`, …). A request retried after
  /// it had begun to answer sends `{"type": "stream_restart"}` first: what
  /// came before it is void.
  Stream<Map<String, Object?>> stream(
    ModelRequest request, {
    CancelToken? cancel,
    void Function(RetryInfo info)? onRetry,
  });

  /// Whether this is Anthropic's own API (beta features are only asked of
  /// it).
  bool get firstParty;

  /// The models the API offers and what each can do (`GET /v1/models`);
  /// null when it cannot say.
  Future<List<Map<String, Object?>>?> models();
}
