import 'pi_process_transport_stub.dart'
    if (dart.library.io) 'pi_process_transport_io.dart'
    as platform;
import 'pi_transport.dart';

Future<PiTransport> startPiProcess(PiLaunch launch) =>
    platform.PiProcessTransport.start(launch);

Future<String> resolvePiExecutable() => platform.resolvePiExecutable();

Future<void> stopPiProcesses() => platform.PiProcessTransport.stopAll();
