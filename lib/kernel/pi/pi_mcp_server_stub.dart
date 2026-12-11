import '../kernel_types.dart' show ApprovalDecision, ApprovalRequest;

class PiMcpServer {
  static final current = PiMcpServer();

  static final Map<
    String,
    ({Object route, Future<ApprovalDecision?> Function(ApprovalRequest) ask})
  >
  _asks = {};

  static Object registerAsk(
    String session,
    Future<ApprovalDecision?> Function(ApprovalRequest) ask,
  ) {
    final route = Object();
    _asks[session] = (route: route, ask: ask);
    return route;
  }

  static void unregisterAsk(String session, [Object? route]) {
    final current = _asks[session];
    if (route == null || current?.route == route) {
      _asks.remove(session);
      PiMcpServer.current.unbindSession(session);
    }
  }

  final Map<String, String> _sessions = {};

  void bindSession(String launch, String conversation) {
    if (launch.isEmpty || conversation.isEmpty) return;
    _sessions[launch] = conversation;
  }

  String? sessionOf(String launch) => _sessions[launch];

  void unbindSession(String launch) => _sessions.remove(launch);

  int get port => 0;

  Uri urlFor(String cwd, {int? remotePort, String? sessionId}) =>
      throw UnsupportedError('Pi MCP tools run on desktop and mobile hosts');

  Future<PiMcpServer> start() async =>
      throw UnsupportedError('Pi MCP tools run on desktop and mobile hosts');

  Future<void> stop() async {}
}
