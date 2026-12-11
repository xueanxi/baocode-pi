import 'package:bao_agent/src/tools/agent_tool.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('subagent model choice is open, not a Claude-family enum', () {
    final properties = (const AgentTool().inputSchema['properties'] as Map)
        .cast<String, Object?>();
    final model = properties['model'] as Map;

    expect(model, isNot(contains('enum')));
    expect(model['description'], contains('inherit'));
    expect(model['description'], contains('model id'));
  });
}
