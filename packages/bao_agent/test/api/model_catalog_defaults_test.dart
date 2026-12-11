import 'package:bao_agent/src/api/model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('built-in core has no Claude model default without configuration', () {
    final catalog = ModelCatalog();

    expect(catalog.resolve('default'), isEmpty);
    expect(catalog.smallFast, isEmpty);
  });

  test('explicit environment selects the main and small-fast models', () {
    final catalog = ModelCatalog({
      'BAOCODE_MODEL': 'deepseek-v4.1-flash',
      'ANTHROPIC_SMALL_FAST_MODEL': 'deepseek-chat',
    });

    expect(catalog.resolve('default'), 'deepseek-v4.1-flash');
    expect(catalog.smallFast, 'deepseek-chat');
  });

  test('Anthropic environment remains supported for compatible providers', () {
    final catalog = ModelCatalog({
      'ANTHROPIC_MODEL': 'compatible-model',
      'ANTHROPIC_DEFAULT_HAIKU_MODEL': 'compatible-fast',
    });

    expect(catalog.resolve('default'), 'compatible-model');
    expect(catalog.smallFast, 'compatible-fast');
  });
}
