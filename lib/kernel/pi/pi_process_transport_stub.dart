import 'pi_transport.dart';

class PiProcessTransport {
  static Future<PiTransport> start(PiLaunch launch) async =>
      throw UnsupportedError(
        'Pi runs on desktop and mobile hosts, not the web',
      );

  static Future<void> stopAll() async {}
}

Future<String> resolvePiExecutable() async =>
    throw UnsupportedError('Pi runs on desktop and mobile hosts, not the web');
