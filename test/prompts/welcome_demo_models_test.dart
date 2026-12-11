import 'dart:io';

import 'package:baocode/workspace/welcome.dart';
import 'package:flutter_test/flutter_test.dart';

/// The welcome demo is a new user's first sight of the app: the models it
/// shows must be a neutral sample, not one vendor's newest.
void main() {
  test('the demo recordings name no vendor models', () {
    for (final locale in WelcomeDemo.locales) {
      final path = WelcomeDemo.asset(locale);
      final text = File(path).readAsStringSync();

      expect(
        text.toLowerCase().contains('claude'),
        isFalse,
        reason: '$path still shows a vendor model',
      );
    }
  });

  test('the demo script asks for the neutral sample models', () {
    final script = File('tool/welcome_demo/script.dart').readAsStringSync();

    expect(
      script.toLowerCase().contains('claude-'),
      isFalse,
      reason: 'tool/welcome_demo/script.dart still names a vendor model',
    );
    expect(script, contains('deepseek-v4.1-flash'));
  });
}
