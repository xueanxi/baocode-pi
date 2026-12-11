import 'package:bao_agent/src/prompts/bundled_skills.dart';
import 'package:bao_agent/src/prompts/system_prompt.dart';
import 'package:flutter_test/flutter_test.dart';

/// One vendor's models, as the built-in core and its skills used to name
/// them: the family names and the model IDs of the newest of them.
final _vendorModels = RegExp(
  r'claude-(?:fable|opus|sonnet|haiku)|'
  r'\b(?:fable|opus|sonnet|haiku) \d',
  caseSensitive: false,
);

void main() {
  test('the core prompt recommends no one vendor\'s models', () {
    final prompt = coreInstructions(productName: 'BaoCode');

    expect(
      prompt.contains(_vendorModels),
      isFalse,
      reason: 'the core must not name a vendor model as the one to use',
    );
    // What it says instead: the model is the user's to choose.
    expect(prompt, contains('# Models'));
    expect(prompt, contains('the user'));
  });

  test('the core prompt leaves the app\'s own default to its user', () {
    final prompt = coreInstructions(productName: 'BaoCode');
    final models = prompt.substring(prompt.indexOf('# Models'));

    expect(models.contains(RegExp(r'newest|most capable')), isTrue);
    expect(
      models.contains('default'),
      isTrue,
      reason: 'it says what an app it builds should default to',
    );
  });

  test('the claude-api skill leaves models and prices to the API', () {
    final skill = bundledSkills.firstWhere((s) => s.name == 'claude-api');

    expect(
      skill.body.contains(_vendorModels),
      isFalse,
      reason: 'model IDs and prices move: it must not list them',
    );
    expect(skill.body, contains('/v1/models'));
  });
}
