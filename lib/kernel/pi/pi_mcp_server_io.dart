import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../claude_code/claude_sdk_tools.dart';
import '../kernel_types.dart' show ApprovalDecision, ApprovalRequest;

/// A loopback MCP HTTP server that exposes BaoCode's in-app tools to Pi.
/// Pi reaches it directly on this machine or through an SSH forward.
class PiMcpServer {
  PiMcpServer._();

  static final current = PiMcpServer._();

  static final Map<
    String,
    ({
      Object route,
      Future<ApprovalDecision?> Function(ApprovalRequest request) ask,
    })
  >
  _asks = {};

  /// Routes a tool's own confirmation to the Pi conversation that launched it.
  /// The returned identity prevents an old process's teardown from removing a
  /// replacement route registered by a restarted process with the same id.
  static Object registerAsk(
    String session,
    Future<ApprovalDecision?> Function(ApprovalRequest request) ask,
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

  /// The real Pi conversation behind a launch-scoped MCP capability. The
  /// launch id routes approvals; tools must see the conversation id.
  final Map<String, String> _sessions = {};

  void bindSession(String launch, String conversation) {
    if (launch.isEmpty || conversation.isEmpty) return;
    _sessions[launch] = conversation;
  }

  String? sessionOf(String launch) => _sessions[launch];

  void unbindSession(String launch) => _sessions.remove(launch);

  HttpServer? _server;
  Future<PiMcpServer>? _starting;
  String _secret = '';
  int _generation = 0;

  int get port => _server?.port ?? 0;

  String _tokenFor(String cwd, String session) {
    if (_secret.isEmpty) return '';
    return Hmac(
      sha256,
      utf8.encode(_secret),
    ).convert(utf8.encode('$cwd\n$session')).toString();
  }

  Uri urlFor(String cwd, {int? remotePort, String? sessionId}) {
    final session = sessionId ?? '';
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: remotePort ?? port,
      path: '/mcp',
      queryParameters: {
        'cwd': cwd,
        if (session.isNotEmpty) 'session': session,
        'token': _tokenFor(cwd, session),
      },
    );
  }

  Future<PiMcpServer> start() async {
    if (_server != null) return this;
    final starting = _starting ??= _start();
    try {
      return await starting;
    } finally {
      if (identical(_starting, starting)) _starting = null;
    }
  }

  Future<PiMcpServer> _start() async {
    if (_server != null) return this;
    final generation = ++_generation;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (generation != _generation) {
      await server.close(force: true);
      throw StateError('Pi MCP server stopped while starting');
    }
    _server = server;
    final random = Random.secure();
    _secret = base64UrlEncode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    server.listen((request) async {
      if (request.method != 'POST' || request.uri.path != '/mcp') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
        return;
      }
      // Bind the capability to this launch's cwd and approval session: knowing
      // one URL must not let its holder impersonate another project or chat.
      final expected = _tokenFor(
        request.uri.queryParameters['cwd'] ?? '',
        request.uri.queryParameters['session'] ?? '',
      );
      final supplied = request.uri.queryParameters['token'];
      if (expected.isEmpty || supplied != expected) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      try {
        final bytes = <int>[];
        await for (final chunk in request) {
          if (bytes.length + chunk.length > 8 * 1024 * 1024) {
            request.response.statusCode = HttpStatus.requestEntityTooLarge;
            await request.response.close();
            return;
          }
          bytes.addAll(chunk);
        }
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map<String, Object?>) {
          request.response.statusCode = HttpStatus.badRequest;
          await request.response.close();
          return;
        }
        final launch = request.uri.queryParameters['session'] ?? '';
        final reply = await ClaudeSdkTools.handle(
          decoded,
          ClaudeSdkCall(
            cwd: request.uri.queryParameters['cwd'] ?? Directory.current.path,
            sessionId: launch.isEmpty ? null : sessionOf(launch) ?? launch,
            ask: _asks[launch]?.ask,
          ),
        );
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(reply));
      } on Object {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write('BaoCode MCP request failed');
      } finally {
        await request.response.close();
      }
    });
    return this;
  }

  Future<void> stop() async {
    _generation++;
    final server = _server;
    _server = null;
    _starting = null;
    _secret = '';
    _sessions.clear();
    await server?.close(force: true);
  }
}
