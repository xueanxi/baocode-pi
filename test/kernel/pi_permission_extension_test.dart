import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/pi/pi_permission_extension.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('registers BaoCode MCP tools in the Pi extension when configured', () {
    final source = piExtensionSource(
      mcpUrl: 'http://127.0.0.1:1234/mcp?cwd=C%3A%5Cwork',
    );

    expect(source, contains('registerMcpServer("baocode"'));
    expect(source, contains('http://127.0.0.1:1234/mcp?cwd=C%3A%5Cwork'));
    expect(source, contains('exposure: "direct"'));
  });

  test('projects plan mode into the Pi extension', () {
    final source = piExtensionSource(planMode: true);

    expect(source, contains('const BAOCODE_PLAN_MODE = true;'));
    expect(source, contains('is not allowed in plan mode.'));
    expect(source, contains('You are in BaoCode plan mode.'));
  });

  test('projects disabled skills, servers and tools into the extension', () {
    final source = piExtensionSource(
      switches: const ExtensionSwitches(
        disabledServers: {'example'},
        disabledTools: {
          'baocode': {'browser'},
        },
        disabledSkills: {'review'},
      ),
    );

    expect(source, contains('BAOCODE_DISABLED_SKILLS'));
    expect(source, contains('BAOCODE_DISABLED_SERVERS'));
    expect(source, contains('BAOCODE_DISABLED_TOOLS'));
    expect(source, contains('"example"'));
    expect(source, contains('"review"'));
    expect(source, contains('"browser"'));
  });
}
