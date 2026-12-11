import 'usage_record.dart';

/// Pi's model requests for the [UsageLedger], read from its RPC events.
///
/// Pi speaks for the model itself rather than through BaoCode's model proxy,
/// so its `message_end` usage is the only record of each request. Pi reports
/// input, output and cache counts separately, plus the cost calculated from
/// its own model catalog; that reported cost is kept with the call.
class PiUsageMeter {
  PiUsageMeter({
    required this.record,
    required this.session,
    required this.model,
    this.promptId,
    this.requestClass = UsageClass.main,
    this.underway,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final void Function(UsageCall call) record;
  final String? Function() session;

  /// The selected Pi model (`provider/model`), when a message does not name
  /// the model that answered it.
  final String? Function() model;

  /// The turn these requests answer, when a call is kept.
  final String? Function()? promptId;

  /// What kind of request this meter keeps: main chat or one-shot auxiliary.
  final UsageClass requestClass;

  final void Function(Object key, UsageCall Function()? progress)? underway;
  final DateTime Function() _clock;

  _PiRequest? _open;
  bool _shown = false;
  bool _closed = false;

  /// A Pi assistant message started.
  void start(Map<String, Object?> message) {
    if (_open != null) close();
    _closed = false;
    _open = _PiRequest(
      at: _clock(),
      provider: _text(message['provider']),
      model: _text(message['model']),
      protocol: _text(message['api']),
    )..take(message['usage']);
    _syncUnderway();
  }

  /// A Pi 1.4+ `message_update`, whose cumulative usage is at the top level,
  /// or an older one whose usage is on its assistant message.
  void update(Map<String, Object?> message, Map<String, Object?> event) {
    if (_closed) return;
    final raw = message['message'];
    final assistant = raw is Map ? raw.cast<String, Object?>() : null;
    final open = _open ??= _PiRequest(
      at: _clock(),
      provider: _text(assistant?['provider']),
      model: _text(assistant?['model']),
      protocol: _text(assistant?['api']),
    );
    open
      ..provider = _text(assistant?['provider']) ?? open.provider
      ..model = _text(assistant?['model']) ?? open.model
      ..protocol = _text(assistant?['api']) ?? open.protocol
      ..take(assistant?['usage'] ?? message['usage']);
    if (open.firstToken == null &&
        const {
          'text_delta',
          'thinking_delta',
          'toolcall_delta',
        }.contains(event['type'])) {
      open.firstToken = _clock().difference(open.at);
    }
    _syncUnderway();
  }

  /// A Pi assistant message ended: one completed model request.
  void end(Map<String, Object?> message) {
    if (_open == null && _closed) return;
    final open = _open ?? _PiRequest(at: _clock());
    open
      ..provider = _text(message['provider']) ?? open.provider
      ..model = _text(message['model']) ?? open.model
      ..protocol = _text(message['api']) ?? open.protocol
      ..take(message['usage'])
      ..stopReason = _text(message['stopReason'])
      ..error = _text(message['errorMessage']);
    _open = null;
    _closed = true;
    if (open.input + open.output + open.cacheRead + open.cacheWrite == 0 &&
        open.error == null &&
        open.stopReason != 'error') {
      _syncUnderway();
      return;
    }
    record(
      _build(
        open,
        status: open.error == null && open.stopReason != 'error' ? 200 : 500,
        duration: _clock().difference(open.at),
      ),
    );
    _syncUnderway();
  }

  /// The turn or process ended before the open request did.
  void close() {
    final open = _open;
    if (open == null) return;
    _open = null;
    _closed = true;
    if (open.input + open.output + open.cacheRead + open.cacheWrite == 0 &&
        open.error == null) {
      underway?.call(this, null);
      _shown = false;
      return;
    }
    record(
      _build(
        open,
        status: UsageCall.cancelledStatus,
        duration: _clock().difference(open.at),
      ),
    );
    underway?.call(this, null);
    _shown = false;
  }

  void _syncUnderway() {
    final tell = underway;
    if (tell == null) return;
    final show = _open != null;
    if (show == _shown) return;
    _shown = show;
    tell(this, show ? _progress : null);
  }

  UsageCall _progress() {
    final open = _open;
    if (open == null) {
      return UsageCall(
        at: _clock(),
        duration: Duration.zero,
        status: 0,
        provider: 'pi',
        model: _fallbackModel(),
        session: session(),
      );
    }
    return _build(open, status: 0, duration: _clock().difference(open.at));
  }

  UsageCall _build(
    _PiRequest request, {
    required int status,
    required Duration duration,
  }) {
    final selected = _selected();
    final provider = request.provider ?? selected?.provider ?? 'pi';
    final model = request.model ?? selected?.model ?? '';
    return UsageCall(
      at: request.at,
      duration: duration,
      firstToken: request.firstToken,
      status: status,
      error: request.error,
      provider: provider,
      providerName: provider == 'pi' ? 'Pi' : 'Pi · $provider',
      protocol: request.protocol,
      model: model,
      session: session(),
      promptId: promptId?.call(),
      requestClass: requestClass,
      input: request.input,
      output: request.output,
      cacheRead: request.cacheRead,
      cacheWrite: request.cacheWrite,
      reasoning: request.reasoning,
      stopReason: request.stopReason,
      reportedCostUsd: request.cost,
    );
  }

  ({String provider, String model})? _selected() {
    final selected = model();
    if (selected == null) return null;
    final at = selected.indexOf('/');
    if (at <= 0 || at == selected.length - 1) return null;
    return (
      provider: selected.substring(0, at),
      model: selected.substring(at + 1),
    );
  }

  String _fallbackModel() => _selected()?.model ?? model() ?? '';
}

class _PiRequest {
  _PiRequest({required this.at, this.provider, this.model, this.protocol});

  final DateTime at;
  String? provider;
  String? model;
  String? protocol;
  String? stopReason;
  String? error;
  Duration? firstToken;
  int input = 0;
  int output = 0;
  int cacheRead = 0;
  int cacheWrite = 0;
  int reasoning = 0;
  double? cost;

  void take(Object? raw) {
    if (raw is! Map) return;
    int count(String key) => switch (raw[key]) {
      final num value => value.toInt(),
      _ => 0,
    };
    input = count('input');
    output = count('output');
    cacheRead = count('cacheRead');
    cacheWrite = count('cacheWrite');
    reasoning = count('reasoning');
    final reported = raw['cost'];
    if (reported is Map && reported['total'] is num) {
      final total = (reported['total'] as num).toDouble();
      // Pi reports zero for models missing from its own price catalog. Treat
      // that as unknown so BaoCode's configured price can still be used.
      if (total > 0) cost = total;
    }
  }
}

String? _text(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}
