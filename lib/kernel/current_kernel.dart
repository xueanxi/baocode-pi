import 'kernel_registry.dart';

/// The kernel selected for new conversations, and therefore for app-level
/// auxiliary work that is not tied to one open chat.
abstract final class CurrentKernel {
  static String? _selected;

  static String get id => _selected ?? KernelRegistry.all.first.id;

  static void select(String? id) => _selected = id;
}
