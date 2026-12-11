/// Settings → General → Pi: the `pi` executable to run. Empty uses the
/// installation on PATH (including npm's global shim on Windows).
abstract final class PiPathSetting {
  static const settingKey = 'pi.path';

  static String? parse(Object? value) => switch (value) {
    final String path when path.trim().isNotEmpty => path.trim(),
    _ => null,
  };

  /// Read from settings.json by main.dart.
  static String? Function() current = () => null;
}
