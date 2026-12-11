/// Whether Claude Code may be started for auxiliary jobs (automatic
/// titles, commit messages and Composer Polish). Pi conversations do not
/// need these calls; deployments that prohibit Claude can leave this off.
abstract final class ClaudeAuxiliarySetting {
  static const settingKey = 'claudeCode.auxiliary';

  /// Tests keep the historical behavior; main.dart applies the product
  /// default (off) when the setting is absent.
  static bool Function() enabled = () => true;

  static bool parse(Object? value, {bool fallback = true}) => switch (value) {
    final bool value => value,
    _ => fallback,
  };
}
