import 'package:flutter/material.dart';

import 'agent_kernel.dart';
import 'claude_code/claude_code_kernel.dart';
import 'pi/pi_kernel.dart';
import 'pi/pi_session_catalog.dart';
import '../remote/remote_claude.dart';
import '../remote/remote_pi.dart';

/// The kernels the user can pick from. Another kernel is an adapter and a
/// line here.
abstract final class KernelRegistry {
  static final KernelDescriptor pi = KernelDescriptor(
    id: 'pi',
    label: 'Pi',
    icon: Icons.data_object_rounded,
    description: 'Your Pi coding agent, models and extensions',
    create: (context) =>
        PiKernel(pi, context, start: startPi, forkSession: forkPiSession),
    catalog: PiCatalog(),
  );

  static final KernelDescriptor claudeCode = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: 'Anthropic’s coding agent',
    create: (context) => ClaudeCodeKernel(
      claudeCode,
      context,
      // On the project's host: this machine, or a remote one's.
      start: startClaude,
      readHistory: readClaudeHistory,
      readHistoryPage: readClaudeHistoryPage,
      readHistoryUntil: (session, {required turns, before, required until}) =>
          readClaudeHistoryPage(
            session,
            turns: turns,
            before: before,
            until: until,
          ),
      searchEarlierHistory: searchClaudeEarlierHistory,
      readGoal: readClaudeGoal,
      forkSession: forkClaudeSession,
      usageOffBy: () => claudeUsageOffByAt(context.cwd),
      rejectTooOld: rejectTooOldClaude,
    ),
    catalog: const ClaudeCatalog(),
  );

  static List<KernelDescriptor> _all = [pi, claudeCode];

  static List<KernelDescriptor> get all => _all;

  /// Replaces the kernels on offer, e.g. with mock ones under test.
  static void use(List<KernelDescriptor> kernels) => _all = kernels;
}
