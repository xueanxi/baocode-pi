import 'package:baocode/kernel/current_kernel.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => CurrentKernel.select(null));

  test('auxiliary work follows the kernel selected for new conversations', () {
    CurrentKernel.select('pi');
    expect(CurrentKernel.id, 'pi');

    CurrentKernel.select('claude-code');
    expect(CurrentKernel.id, 'claude-code');
  });

  test('without an explicit selection the first offered kernel is used', () {
    CurrentKernel.select(null);
    expect(CurrentKernel.id, KernelRegistry.all.first.id);
  });
}
