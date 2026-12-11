import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../chat/chat_models.dart';
import '../../usage/usage_ledger.dart';
import '../../usage/usage_record.dart';
import '../claude_code/claude_sdk_tools.dart';
import '../extension_switches.dart';
import '../agent_kernel.dart';
import '../kernel_event.dart';
import '../kernel_types.dart';
import '../queued_messages.dart';
import '../unified_diff.dart';
import 'pi_history.dart';
import 'pi_process_transport.dart';
import 'pi_session_catalog.dart';
import 'pi_transport.dart';

/// Adapts Pi's JSON-lines RPC protocol to BaoCode's kernel interface.
///
/// Pi owns models, authentication, tools, skills, extensions and its native
/// session file. This adapter owns presentation, message queueing and the
/// approval bridge loaded by [startPiProcess].
class PiKernel
    with KernelEventSource
    implements
        AgentKernel,
        SelectsModel,
        SelectsEffort,
        SelectsPermission,
        SelectsMode,
        StartsPlans,
        ProvidesCommands,
        ReportsContext,
        ReportsUsage,
        QueuesMessages,
        RewindsConversation,
        ForksConversation,
        RunsBackgroundTasks,
        AcceptsImages,
        LoadsHistory,
        RenamesSession {
  PiKernel(
    this.descriptor,
    this._context, {
    this._start = startPiProcess,
    PiHistoryReader? readHistory,
    PiForkSession? forkSession,
  }) : _readHistory = readHistory ?? readPiHistory,
       _forkSession = forkSession {
    final settings = _context.settings;
    final requested = settings[KernelChoiceKind.model.name];
    _model = LocalChoice(
      [
        if (requested != null)
          KernelOption(requested, requested, Icons.data_object_rounded, ''),
      ],
      selected: requested,
      onChanged: _selectModel,
    );
    _permission = LocalChoice(
      _permissions,
      selected: PiPermissionMode.parse(
        settings[KernelChoiceKind.permission.name],
      ).launchValue,
      onChanged: _permissionChanged,
    );
    _mode = LocalChoice(
      _modes,
      selected: settings[KernelChoiceKind.mode.name] == 'plan'
          ? 'plan'
          : 'agent',
      onChanged: _modeChanged,
    );
    _subscription = null;
    ExtensionSwitches.changes?.addListener(_switchesChanged);
  }

  final KernelContext _context;
  final PiTransportFactory _start;
  final PiHistoryReader? _readHistory;
  final PiForkSession? _forkSession;

  @override
  final KernelDescriptor descriptor;

  PiTransport? _transport;
  StreamSubscription<Map<String, Object?>>? _subscription;
  Future<void>? _starting;
  Future<void>? _restarting;
  Future<void>? _aborting;
  int _generation = 0;
  bool _releasing = false;
  bool _disposed = false;

  KernelHealth _health = const KernelHealth(KernelHealthStatus.idle);

  KernelWorkspace? get _workspace => _context.workspace?.call();

  QueuedMessages get _queuedMessages =>
      _workspace?.queuedMessages ?? QueuedMessages.current();

  @override
  KernelHealth get health => _health;

  void _setHealth(KernelHealth value) {
    if (_disposed) return;
    _health = value;
    emitInfoChanged();
  }

  @override
  late final KernelChoiceSource model = _model;
  late final LocalChoice _model;

  @override
  late final ModelSetting effort = _PiEffort(this);

  @override
  late final KernelChoiceSource permission = _permission;
  late final LocalChoice _permission;

  static const _modes = [
    KernelOption(
      'agent',
      'Agent',
      Icons.auto_awesome_outlined,
      'Explore and implement changes',
    ),
    KernelOption(
      'plan',
      'Plan',
      Icons.assignment_outlined,
      'Analyze first and approve a plan before building',
    ),
  ];

  @override
  late final KernelChoiceSource mode = _mode;
  late final LocalChoice _mode;

  static const _permissions = [
    KernelOption(
      'supervised',
      'Supervised',
      Icons.shield_outlined,
      'Ask before commands, edits and extension tools',
    ),
    KernelOption(
      'accept-edits',
      'Auto-accept edits',
      Icons.edit_outlined,
      'Allow workspace edits; ask before other tools',
      caution: true,
    ),
    KernelOption(
      'full-access',
      'Full access',
      Icons.lock_open_rounded,
      'Run every Pi tool without asking',
      caution: true,
    ),
  ];

  @override
  List<KernelCommand> commands = const [];

  @override
  int contextWindow = 0;

  @override
  bool loadingHistory = false;

  @override
  bool hasEarlierHistory = false;

  @override
  bool loadingEarlier = false;

  @override
  String? get sessionId => _sessionId;
  String? _sessionId;

  @override
  Future<void> get stopped => _transport?.stopped ?? Future<void>.value();

  int _requests = 0;
  final Map<String, Completer<Map<String, Object?>>> _responses = {};
  final Map<String, Map<String, Object?>> _models = {};
  final Map<String, List<KernelOption>> _efforts = {};
  final Map<String, String> _selectedEfforts = {};
  final Map<String, ({String id, String key})> _interactions = {};
  final Map<String, Completer<ApprovalDecision?>> _sdkApprovals = {};
  final Map<String, String> _sdkApprovalKeys = {};
  String _mcpSession = '';
  final Set<String> _sessionApprovals = {};

  final List<KernelTurn> _queue = [];
  // BaoCode turn id to Pi entry id. Null until the active branch is read;
  // empty for handled slash commands that never entered Pi's message tree.
  final List<(String, String?)> _userTurns = [];
  bool _historyLoaded = false;
  bool _rewindCommandAvailable = false;
  final Set<String> _sent = {};
  KernelTurn? _active;
  DateTime? _turnStarted;
  final Map<String, int> _textLength = {};
  final Map<String, StringBuffer> _thinking = {};
  final Map<String, Stopwatch> _thinkingClock = {};
  final Map<String, DateTime> _toolStarted = {};
  final Map<String, Map<String, Object?>> _tools = {};
  final Map<String, KernelTask> _tasks = {};
  final Map<String, _PiBackgroundTask> _backgroundTasks = {};
  final Map<String, DateTime> _stopDeadlines = {};
  Timer? _taskTimer;
  bool _pollingTasks = false;
  int _assistantMessages = 0;
  int _assistantEnds = 0;
  final Set<int> _recordedUsageEnds = {};
  DateTime? _messageStartedAt;
  double? _sessionCost;
  TurnUsage? _turnUsage;
  String _turnPlanText = '';
  int _planRounds = 0;
  PlanItem? _awaitingPlan;
  String? _awaitingPlanId;
  bool _startsPlan = false;
  bool _pumping = false;
  String? _launchedPermission;
  String? _launchedMode;
  String? _pendingTitle;
  ExtensionSwitches _launchedSwitches = ExtensionSwitches.none;
  bool _switchesDirty = false;

  void _switchesChanged() {
    if (ExtensionSwitches.current() == _launchedSwitches) return;
    _switchesDirty = true;
    if (_active == null && _health.status == KernelHealthStatus.ready) {
      unawaited(_restart());
    }
  }

  static const _thinkingLevels = [
    'off',
    'minimal',
    'low',
    'medium',
    'high',
    'xhigh',
    'max',
  ];

  @override
  void prepare() {
    unawaited(_ensureStarted());
  }

  Future<void> _ensureStarted() async {
    if (_restarting case final restarting?) await restarting;
    if (_transport != null && _health.status == KernelHealthStatus.ready) {
      return;
    }
    // A failed stream may still have a live child. Never start a second
    // process against the same native session file.
    if (_transport != null) _closeTransport();
    final generation = _generation;
    await (_starting ??= _startProcess(generation));
  }

  Future<void> _startProcess(int generation) async {
    if (_disposed || generation != _generation) return;
    _releasing = false;
    _setHealth(const KernelHealth(KernelHealthStatus.starting));
    try {
      final cwd = _context.cwd ?? _context.resume?.cwd ?? '.';
      final workspace = _workspace;
      final permissionMode = PiPermissionMode.parse(permission.selected);
      _launchedPermission = permissionMode.launchValue;
      _launchedMode = mode.selected ?? 'agent';
      _launchedSwitches = ExtensionSwitches.current();
      _mcpSession =
          'pi-${DateTime.now().microsecondsSinceEpoch}-${math.Random().nextInt(1 << 32)}';
      _switchesDirty = false;
      final transport = await _start(
        PiLaunch(
          cwd: cwd,
          sessionPath: _sessionFile ?? _context.resume?.path,
          permissionMode: permissionMode,
          switches: _launchedSwitches,
          mcpSession: _mcpSession,
          onMcpAsk: _askFromSdk,
          additionalDirectories: [
            ...?workspace?.folders,
            ...?workspace?.reaches,
          ],
          instructions: workspace?.instructions ?? '',
          ownPrompt: workspace?.ownPrompt ?? false,
          tools: workspace?.tools,
          userServers: workspace?.userServers ?? false,
          allowedTools: workspace?.allowedTools ?? const [],
          approvesAll: workspace?.approvesAll ?? false,
          planMode: _launchedMode == 'plan',
        ),
      );
      if (_disposed || _releasing || generation != _generation) {
        transport.close();
        return;
      }
      _transport = transport;
      _subscription = transport.messages.listen(
        (message) {
          if (generation == _generation) _receive(message);
        },
        onError: (Object error) {
          if (generation == _generation) _transportError(error);
        },
        onDone: () {
          if (generation == _generation) _transportDone();
        },
      );
      final state = await _request('get_state');
      if (generation != _generation) return;
      _applyState(state);
      await _discoverModels();
      if (generation != _generation) return;
      await _discoverCommands();
      if (generation != _generation) return;
      await _loadHistory();
      if (generation != _generation) return;
      if (_pendingTitle case final title?) {
        _pendingTitle = null;
        _sendRename(title);
      }
      _setHealth(KernelHealth.ready);
      emitInfoChanged();
      if (_switchesDirty) {
        unawaited(_restart());
        return;
      }
      if (_queue.isNotEmpty) unawaited(_pump());
    } on Object catch (error) {
      if (generation != _generation || _disposed) return;
      _setHealth(
        KernelHealth(
          KernelHealthStatus.failed,
          message: 'Pi could not start',
          detail: '$error',
        ),
      );
      _closeTransport();
      rethrow;
    } finally {
      if (generation == _generation) _starting = null;
    }
  }

  Future<Map<String, Object?>> _request(
    String type, [
    Map<String, Object?> fields = const {},
    Duration? timeout = const Duration(seconds: 45),
  ]) async {
    final transport = _transport;
    if (transport == null) throw StateError('Pi is not running');
    final id = 'bao-${++_requests}';
    final response = Completer<Map<String, Object?>>();
    _responses[id] = response;
    transport.write({'id': id, 'type': type, ...fields});
    try {
      final pending = response.future;
      return timeout == null ? await pending : await pending.timeout(timeout);
    } finally {
      _responses.remove(id);
    }
  }

  Future<void> _discoverModels() async {
    final data = await _request('get_available_models');
    final rawModels = data['models'];
    final options = <KernelOption>[];
    _models.clear();
    if (rawModels is List) {
      for (final raw in rawModels.whereType<Map>()) {
        final provider = '${raw['provider'] ?? ''}';
        final id = '${raw['id'] ?? ''}';
        if (provider.isEmpty || id.isEmpty) continue;
        final slug = '$provider/$id';
        final name = '${raw['name'] ?? id}';
        _models[slug] = raw.cast<String, Object?>();
        options.add(
          KernelOption(
            slug,
            name,
            Icons.data_object_rounded,
            provider,
            group: KernelOptionGroup(provider, provider),
          ),
        );
      }
    }
    final state = await _request('get_state');
    final reported = _modelSlug(state['model']);
    if (reported != null && !options.any((o) => o.id == reported)) {
      options.add(
        KernelOption(reported, reported, Icons.data_object_rounded, 'Pi'),
      );
    }
    final requested = _model.selected;
    _model
      ..options = options
      ..reported = reported ?? options.firstOrNull?.id;
    if (requested != null &&
        !options.any((option) => option.id == requested) &&
        reported != requested) {
      _notice(
        'BaoCode model "$requested" is not configured in Pi. '
        'Using Pi model "${_model.selected ?? reported ?? 'default'}".',
        NoticeKind.warning,
      );
    }
    _applyState(state);
    final selected = _model.selected;
    if (selected != null) {
      contextWindow = _int(_models[selected]?['contextWindow']);
      unawaited(_discoverEffort(selected));
    }
  }

  Future<void> _discoverCommands() async {
    try {
      final data = await _request('get_commands');
      final raw = data['commands'];
      _rewindCommandAvailable =
          raw is List &&
          raw.any(
            (command) => command is Map && command['name'] == 'baocode_rewind',
          );
      commands = [
        const KernelCommand(
          'compact',
          'Summarize the conversation',
          Icons.compress_rounded,
        ),
        if (raw is List)
          for (final command in raw.whereType<Map>())
            if (command['name'] is String &&
                command['name'] != 'baocode_rewind')
              KernelCommand(
                '${command['name']}',
                '${command['description'] ?? ''}',
                Icons.terminal_rounded,
              ),
      ];
    } on Object {
      commands = const [];
      _rewindCommandAvailable = false;
    }
  }

  Future<void> _discoverEffort(String model) async {
    try {
      final data = await _request('get_available_thinking_levels');
      final levels =
          (data['levels'] is List ? data['levels'] as List : const [])
              .whereType<String>()
              .where(_thinkingLevels.contains)
              .toList();
      if (levels.isNotEmpty) {
        _efforts[model] = [
          for (final level in levels)
            KernelOption(
              level,
              _effortLabel(level),
              Icons.psychology_outlined,
              '',
            ),
        ];
        emitInfoChanged();
      }
    } on Object {
      // Older Pi versions may not expose thinking levels.
    }
  }

  Future<void> _loadHistory() async {
    final resume = _context.resume;
    final read = _readHistory;
    if (_historyLoaded || resume == null || read == null) return;
    _historyLoaded = true;
    loadingHistory = true;
    emitInfoChanged();
    try {
      final List<Map<String, Object?>> branch;
      try {
        branch = _activeBranch(await _request('get_entries'));
      } on Object catch (error) {
        _notice(
          'Could not read the active Pi branch: $error',
          NoticeKind.error,
        );
        return;
      }
      final records = piHistoryOnBranch(await read(resume), branch);
      if (!_disposed && records.isNotEmpty) {
        _userTurns.addAll([
          for (final record in records)
            if (record.item is UserMessageItem) (record.id, record.id),
        ]);
        emit(
          HistoryPrepended(nextSeq, [
            for (final record in records) (record.id, record.item),
          ]),
        );
      }
    } finally {
      loadingHistory = false;
      emitInfoChanged();
    }
  }

  @override
  Future<void> loadEarlier() async {}

  @override
  Future<List<({String promptUuid, int occurrences})>> searchEarlier(
    RegExp pattern,
  ) async => const [];

  @override
  Future<void> loadUntil(String promptUuid) async {}

  void _applyState(Map<String, Object?> state) {
    _sessionId = state['sessionId'] is String
        ? state['sessionId'] as String
        : _sessionId;
    _sessionFile = state['sessionFile'] is String
        ? state['sessionFile'] as String
        : _sessionFile;
    final slug = _modelSlug(state['model']);
    if (slug != null && _models.containsKey(slug)) _model.reported = slug;
    final thinking = state['thinkingLevel'] is String
        ? state['thinkingLevel'] as String
        : null;
    if (thinking != null) _selectedEfforts[_model.selected ?? ''] = thinking;
  }

  String? _sessionFile;

  static String? _modelSlug(Object? raw) {
    if (raw is! Map) return null;
    final provider = raw['provider'];
    final id = raw['id'];
    if (provider is! String || id is! String) return null;
    return '$provider/$id';
  }

  Future<void> _selectModel(String id) async {
    final at = id.indexOf('/');
    if (at <= 0) return;
    try {
      final model = await _request('set_model', {
        'provider': id.substring(0, at),
        'modelId': id.substring(at + 1),
      });
      contextWindow = _int(model['contextWindow']);
      final state = await _request('get_state');
      final actual = state['thinkingLevel'] is String
          ? state['thinkingLevel'] as String
          : null;
      final previous = _selectedEfforts[id];
      if (previous != null && previous != actual) {
        await _request('set_thinking_level', {'level': previous});
      } else if (actual != null) {
        _selectedEfforts[id] = actual;
      }
      _applyState(state);
      emitInfoChanged();
      await _discoverEffort(id);
    } on Object catch (error) {
      _notice('Could not switch Pi model: $error', NoticeKind.error);
    }
  }

  Future<void> _selectEffort(String model, String level) async {
    _selectedEfforts[model] = level;
    emitInfoChanged();
    try {
      await _request('set_thinking_level', {'level': level});
    } on Object catch (error) {
      _notice('Could not set Pi thinking level: $error', NoticeKind.error);
    }
  }

  void _modeChanged(String id) {
    if (_active != null || _starting != null || _restarting != null) {
      _mode.reported = _launchedMode;
      emitInfoChanged();
      return;
    }
    unawaited(_restart());
  }

  @override
  void startBuilding() {
    if (_mode.selected != 'plan') return;
    _startsPlan = true;
    _mode.select('agent');
    final plan = _awaitingPlan;
    if (plan == null) return;
    final id = _awaitingPlanId;
    _awaitingPlan = null;
    _awaitingPlanId = null;
    emit(
      ItemUpserted(
        nextSeq,
        id ?? 'pi-plan-approved',
        plan.copyWith(status: PlanStatus.approved),
      ),
    );
  }

  @override
  List<RateLimitWindow> get accountLimits => const [];

  @override
  String? get usageAccount => null;

  @override
  Future<void> refreshUsage({bool force = false}) async {
    _reportStats();
  }

  void _reportStats() => emit(
    StatsReported(
      nextSeq,
      UsageStats(costUsd: _sessionCost, account: usageAccount),
    ),
  );

  void _recordUsage(Map raw) {
    final index = _assistantEnds++;
    if (!_recordedUsageEnds.add(index)) return;
    final started = _messageStartedAt ?? DateTime.now();
    _messageStartedAt = null;
    final usage = raw['usage'];
    if (usage is! Map) return;
    int? number(String key) =>
        usage[key] is num ? (usage[key] as num).toInt() : null;
    final timestamp = raw['timestamp'];
    final at = timestamp is num
        ? DateTime.fromMillisecondsSinceEpoch(timestamp.toInt())
        : started;
    final cost = usage['cost'];
    final totalCost = cost is Map && cost['total'] is num
        ? (cost['total'] as num).toDouble()
        : null;
    if (totalCost != null) {
      _sessionCost = (_sessionCost ?? 0) + totalCost;
    }
    UsageLedger.current.record(
      UsageCall(
        at: at,
        duration: DateTime.now().difference(started),
        status: raw['stopReason'] == 'error' ? 500 : 200,
        provider: raw['provider'] is String ? raw['provider'] as String : 'pi',
        model: raw['model'] is String ? raw['model'] as String : 'pi',
        session: _sessionId,
        promptId: _active?.id,
        input: number('input') ?? 0,
        output: number('output') ?? 0,
        cacheRead: number('cacheRead') ?? 0,
        cacheWrite: number('cacheWrite') ?? 0,
        reasoning: number('reasoning') ?? 0,
        stopReason: raw['stopReason'] is String
            ? raw['stopReason'] as String
            : null,
        sessionTitle: _context.resume?.title,
        project: _context.cwd ?? _context.resume?.cwd,
      ),
    );
    _reportStats();
  }

  void _permissionChanged(String id) {
    if (_active != null || _starting != null || _restarting != null) {
      _permission.reported = _launchedPermission;
      emitInfoChanged();
      return;
    }
    unawaited(_restart());
  }

  Future<void> _restart() async {
    if (_active != null || _restarting != null) return;
    final restarting = _performRestart();
    _restarting = restarting;
    try {
      await restarting;
    } finally {
      if (identical(_restarting, restarting)) _restarting = null;
      if (_switchesDirty && !_disposed) unawaited(_restart());
    }
  }

  Future<void> _performRestart() async {
    final previous = _starting;
    _generation++;
    _releasing = true;
    _closeTransport();
    if (previous != null) {
      try {
        await previous;
      } on Object {
        // The superseded start owns its failure; the new one reports its own.
      }
    }
    if (_disposed) return;
    _starting = null;
    _releasing = false;
    final generation = _generation;
    await (_starting = _startProcess(generation));
  }

  // --- Turns -----------------------------------------------------------------

  @override
  bool get canFork =>
      _forkSession != null && _sessionId != null && _sessionFile != null;

  @override
  Future<SessionRecord?> fork({String? before, required String title}) async {
    final (forkSession, id, path) = (_forkSession, _sessionId, _sessionFile);
    if (forkSession == null || id == null || path == null) return null;
    final into = _newSessionId();
    final cwd = _context.cwd ?? _context.resume?.cwd ?? '.';
    try {
      final branch = _activeBranch(await _request('get_entries'));
      final forkedPath = await forkSession(
        cwd: cwd,
        session: SessionRecord(
          id: id,
          title: title,
          updatedAt: DateTime.now(),
          cwd: cwd,
          path: path,
        ),
        into: into,
        branch: branch,
        before: before,
        title: title,
      );
      return SessionRecord(
        id: into,
        title: title,
        updatedAt: DateTime.now(),
        cwd: cwd,
        path: forkedPath,
      );
    } on Object catch (error) {
      emit(
        ItemUpserted(
          nextSeq,
          'fork:${before ?? id}',
          NoticeItem(NoticeKind.error, 'Could not fork: $error'),
        ),
      );
      return null;
    }
  }

  static final _random = math.Random.secure();

  static String _newSessionId() {
    String hex(int length) =>
        [for (var i = 0; i < length; i++) _random.nextInt(16).toRadixString(16)]
            .join();
    final variant = (8 + _random.nextInt(4)).toRadixString(16);
    return '${hex(8)}-${hex(4)}-4${hex(3)}-$variant${hex(3)}-${hex(12)}';
  }

  @override
  void rename(String title) {
    if (_transport == null) {
      _pendingTitle = title;
      return;
    }
    _sendRename(title);
  }

  void _sendRename(String title) {
    _transport?.write({
      'id': 'bao-${++_requests}',
      'type': 'set_session_name',
      'title': title,
    });
  }

  @override
  void send(KernelTurn turn) {
    if (_disposed || !_sent.add(turn.id)) return;
    if (_startsPlan) {
      _startsPlan = false;
      turn = KernelTurn(
        id: turn.id,
        text: turn.text,
        mentions: turn.mentions,
        images: turn.images,
        now: turn.now,
        notes: [...turn.notes, 'The user approved the plan. Implement it now.'],
      );
    }
    _userTurns.add((turn.id, null));
    if (_active != null &&
        _queuedMessages == QueuedMessages.duringTurn &&
        !turn.now) {
      unawaited(_steer(turn));
      return;
    }
    final queued = _active != null || _queue.isNotEmpty;
    if (turn.now && _active != null) {
      _queue.removeWhere((item) => item.id == turn.id);
      _queue.insert(0, turn);
      _abort();
      return;
    }
    _queue.add(turn);
    if (queued) {
      emit(ItemUpserted(nextSeq, turn.id, _userItem(turn, queued: true)));
      emit(QueueReordered(nextSeq, [for (final item in _queue) item.id]));
    }
    unawaited(_pump());
  }

  Future<void> _steer(KernelTurn turn) async {
    emit(ItemUpserted(nextSeq, turn.id, _userItem(turn)));
    try {
      await _ensureStarted();
      if (_active == null) {
        _queue.add(turn);
        unawaited(_pump());
        return;
      }
      final result = await _request('prompt', {
        'message': [
          turn.text,
          ...turn.notes,
        ].where((part) => part.trim().isNotEmpty).join('\n\n'),
        'images': [
          for (final image in turn.images)
            {
              'type': 'image',
              'data': base64Encode(image.bytes),
              'mimeType': image.mediaType,
            },
        ],
        'streamingBehavior': 'steer',
      }, null);
      if (result['disposition'] == 'handled') _markWithoutNativeEntry(turn.id);
    } on Object catch (error) {
      _notice('Pi: $error', NoticeKind.error);
    }
  }

  Future<void> _pump() async {
    if (_pumping || _disposed) return;
    if (_switchesDirty) {
      unawaited(_restart());
      return;
    }
    _pumping = true;
    try {
      while (_active == null && _queue.isNotEmpty && !_disposed) {
        final turn = _queue.removeAt(0);
        emit(QueueReordered(nextSeq, [for (final item in _queue) item.id]));
        _active = turn;
        _turnStarted = DateTime.now();
        _turnUsage = null;
        _turnPlanText = '';
        emit(TurnStarted(nextSeq, turn.id));
        emit(ItemUpserted(nextSeq, turn.id, _userItem(turn)));
        try {
          await _ensureStarted();
          if (_aborting case final aborting?) await aborting;
          if (_active != turn) continue;
          final text = [
            turn.text,
            ...turn.notes,
          ].where((part) => part.trim().isNotEmpty).join('\n\n');
          final result = await _request('prompt', {
            'message': text,
            'images': [
              for (final image in turn.images)
                {
                  'type': 'image',
                  'data': base64Encode(image.bytes),
                  'mimeType': image.mediaType,
                },
            ],
          }, null);
          if (_active != turn) continue;
          if (result['disposition'] == 'handled') {
            _markWithoutNativeEntry(turn.id);
            _endTurn(turn, interrupted: false);
          } else if (result['disposition'] == null) {
            // Older Pi versions omit the disposition for handled commands.
            unawaited(_settleIfIdle(turn));
          }
        } on Object catch (error) {
          if (_active == turn) {
            _notice('Pi: $error', NoticeKind.error);
            _endTurn(turn, interrupted: false);
          }
        }
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _settleIfIdle(KernelTurn turn) async {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (_disposed || _active != turn || _transport == null) return;
    try {
      final state = await _request(
        'get_state',
        const {},
        const Duration(seconds: 2),
      );
      if (_active == turn && state['isStreaming'] == false) {
        _endTurn(turn, interrupted: false);
      }
    } on Object {
      // A real agent run settles through agent_settled; a failed probe is
      // reported by the normal transport health path.
    }
  }

  UserMessageItem _userItem(KernelTurn turn, {bool queued = false}) =>
      UserMessageItem(
        text: turn.text,
        images: turn.images,
        queued: queued,
        sentAt: _turnStarted,
      );

  Future<void> _abort() async {
    final transport = _transport;
    _aborting = transport == null
        ? Future.value()
        : _request('abort').then<void>((_) {}, onError: (Object _) {});
    final active = _active;
    if (active != null) _endTurn(active, interrupted: true);
    await _aborting;
    unawaited(_pump());
  }

  @override
  void cancel() {
    if (_active != null) unawaited(_abort());
  }

  @override
  Future<bool> cancelQueued(String turnId) async {
    final index = _queue.indexWhere((turn) => turn.id == turnId);
    if (index < 0) return false;
    _queue.removeAt(index);
    final turn = _userTurns.indexWhere((item) => item.$1 == turnId);
    if (turn >= 0) _userTurns.removeAt(turn);
    emit(ItemRemoved(nextSeq, turnId));
    emit(QueueReordered(nextSeq, [for (final turn in _queue) turn.id]));
    return true;
  }

  @override
  void sendQueuedNow(String turnId) {
    final index = _queue.indexWhere((turn) => turn.id == turnId);
    if (index < 0) return;
    final turn = _queue.removeAt(index);
    _queue.insert(0, turn);
    if (_active != null) {
      unawaited(_abort());
    } else {
      unawaited(_pump());
    }
  }

  @override
  void moveQueued(String turnId, int index) {
    final old = _queue.indexWhere((turn) => turn.id == turnId);
    if (old < 0) return;
    final turn = _queue.removeAt(old);
    _queue.insert(index.clamp(0, _queue.length), turn);
    emit(QueueReordered(nextSeq, [for (final item in _queue) item.id]));
  }

  void _markWithoutNativeEntry(String turnId) {
    final index = _userTurns.indexWhere((turn) => turn.$1 == turnId);
    if (index < 0 || _userTurns[index].$2 != null) return;
    _userTurns[index] = (turnId, '');
  }

  @override
  Future<bool> rewind({
    required String itemId,
    required int index,
    required int turns,
    String? lastSeen,
  }) async {
    if (!_rewindCommandAvailable) {
      return _rewindFailed('Pi does not support rewinding this session');
    }
    try {
      final before = await _request('get_entries');
      final branch = _activeBranch(before);
      final users = [
        for (final entry in branch)
          if (_isUserEntry(entry)) entry,
      ];
      // Live turns keep BaoCode ids in the UI; resolve them against Pi's
      // active branch in send order before asking Pi to rewind.
      var cursor = 0;
      for (var i = 0; i < _userTurns.length; i++) {
        final (turnId, entryId) = _userTurns[i];
        if (entryId == '') continue;
        if (entryId == null) {
          if (cursor >= users.length) {
            return _rewindFailed('Pi message history changed elsewhere');
          }
          _userTurns[i] = (turnId, '${users[cursor++]['id']}');
        } else {
          final at = users.indexWhere((entry) => entry['id'] == entryId);
          if (at < 0) {
            return _rewindFailed('Pi message history changed elsewhere');
          }
          cursor = at + 1;
        }
      }
      final turn = _userTurns.indexWhere(
        (item) => item.$1 == itemId || item.$2 == itemId,
      );
      if (turn < 0) return _rewindFailed('Message was not found in Pi');
      final entryId = _userTurns[turn].$2;
      final target = branch.firstWhere((entry) => entry['id'] == entryId);
      final parent = target['parentId'];
      final result = await _request('prompt', {
        'message': '/baocode_rewind $entryId',
      });
      if (result['disposition'] != 'handled') {
        return _rewindFailed('Pi did not accept the rewind');
      }
      final after = await _request('get_entries');
      if (after['leafId'] != parent) {
        return _rewindFailed('Pi did not rewind the conversation');
      }
      _userTurns.removeRange(turn, _userTurns.length);
      emit(Rewound(nextSeq, itemId: itemId, index: index));
      return true;
    } on Object catch (error) {
      return _rewindFailed('$error');
    }
  }

  bool _rewindFailed(String detail) {
    _notice('Could not rewind Pi conversation: $detail', NoticeKind.error);
    return false;
  }

  List<Map<String, Object?>> _activeBranch(Map<String, Object?> data) {
    final raw = data['entries'];
    if (raw is! List) return const [];
    // get_entries also contains abandoned branches: only the leaf's ancestry
    // is the conversation Pi will send to the model.
    return piActiveBranch(
      raw.whereType<Map>().map((entry) => entry.cast<String, Object?>()),
      leafId: data['leafId'] is String ? data['leafId'] as String : null,
    );
  }

  bool _isUserEntry(Map<String, Object?> entry) {
    final message = entry['message'];
    return entry['type'] == 'message' &&
        message is Map &&
        message['role'] == 'user';
  }

  void _endTurn(KernelTurn turn, {required bool interrupted}) {
    if (_active != turn) return;
    _active = null;
    for (final id in [..._thinking.keys]) {
      emit(ItemCompleted(nextSeq, id));
    }
    _thinking.clear();
    for (final id in [..._textLength.keys]) {
      emit(ItemCompleted(nextSeq, id));
    }
    _textLength.clear();
    for (final id in [..._tools.keys]) {
      _toolCompleted(id, isError: interrupted);
    }
    for (final entry in _interactions.entries) {
      _transport?.write({
        'type': 'extension_ui_response',
        'id': entry.value.id,
        'cancelled': true,
      });
      emit(InteractionResolved(nextSeq, entry.key));
    }
    _interactions.clear();
    for (final entry in _sdkApprovals.entries) {
      emit(InteractionResolved(nextSeq, entry.key));
      if (!entry.value.isCompleted) entry.value.complete(ApprovalDecision.deny);
    }
    _sdkApprovals.clear();
    _sdkApprovalKeys.clear();
    emit(
      TurnEnded(
        nextSeq,
        turn.id,
        interrupted: interrupted,
        worked: _turnStarted == null
            ? null
            : DateTime.now().difference(_turnStarted!),
        usage: _turnUsage,
        finishedAt: DateTime.now(),
      ),
    );
    if (_launchedMode == 'plan' &&
        !interrupted &&
        _turnPlanText.trim().isNotEmpty) {
      final text = _turnPlanText.trim();
      final id = 'pi-plan-${turn.id}';
      final plan = PlanItem(
        path: '',
        round: ++_planRounds,
        title: PlanItem.titleOf(text),
        text: text,
        status: PlanStatus.awaiting,
        writes: 1,
      );
      _awaitingPlan = plan;
      _awaitingPlanId = id;
      emit(ItemUpserted(nextSeq, id, plan));
    }
    _turnPlanText = '';
    _turnUsage = null;
    if (_switchesDirty && _active == null) unawaited(_restart());
    unawaited(_pump());
  }

  // --- RPC -------------------------------------------------------------------

  void _receive(Map<String, Object?> message) {
    try {
      _receiveMessage(message);
    } on Object catch (error) {
      _transportError(error);
    }
  }

  void _receiveMessage(Map<String, Object?> message) {
    if (_disposed) return;
    final type = message['type'];
    if (type == 'response') {
      final id = message['id'];
      final response = _responses.remove(id);
      if (response == null) return;
      if (message['success'] == false) {
        response.completeError(
          PiRpcException('${message['error'] ?? 'Pi request failed'}'),
        );
      } else {
        response.complete(
          (message['data'] as Map?)?.cast<String, Object?>() ?? const {},
        );
      }
      return;
    }
    if (type == 'extension_ui_request') {
      _extensionRequest(message);
      return;
    }
    switch (type) {
      case 'agent_settled':
        final active = _active;
        if (active != null) _endTurn(active, interrupted: false);
      case 'message_start':
        final raw = message['message'];
        if (raw is Map && raw['role'] == 'assistant') {
          _assistantMessages++;
          _messageStartedAt = DateTime.now();
        }
      case 'message_update':
        _messageUpdate(message);
      case 'message_end':
        _messageEnd(message);
      case 'tool_execution_start':
        _toolStartedEvent(message);
      case 'tool_execution_update':
        _toolUpdatedEvent(message);
      case 'tool_execution_end':
        _toolEndedEvent(message);
      case 'compaction_start':
        emit(
          ActivityReported(
            nextSeq,
            KernelActivity(KernelActivityKind.compacting, DateTime.now()),
          ),
        );
      case 'compaction_end':
        emit(ActivityReported(nextSeq, null));
      case 'auto_retry_start':
        _notice(
          '${message['errorMessage'] ?? 'Pi provider request failed'}; retrying…',
          NoticeKind.retry,
        );
      case 'extension_error':
        final detail = message['error'] is String
            ? message['error'] as String
            : 'unknown extension error';
        _notice('Pi extension error: $detail', NoticeKind.error);
        _setHealth(
          KernelHealth(
            KernelHealthStatus.failed,
            message: 'Pi extension failed to load',
            detail: detail,
          ),
        );
        _closeTransport();
        final active = _active;
        if (active != null) _endTurn(active, interrupted: false);
      case 'baocode_process_exit':
        final detail = message['detail'] is String
            ? message['detail'] as String
            : null;
        _setHealth(
          KernelHealth(
            KernelHealthStatus.failed,
            message: 'Pi stopped unexpectedly',
            detail: detail == null || detail.isEmpty
                ? 'Exit code ${message['code']}'
                : detail,
          ),
        );
        final active = _active;
        if (active != null) _endTurn(active, interrupted: false);
    }
  }

  void _messageUpdate(Map<String, Object?> message) {
    final raw = message['message'];
    // Pi 1.4+ omits the cumulative assistant snapshot from RPC streaming
    // events; usage lives at the top level. Older versions include both in
    // `message`, so keep accepting that shape as well.
    if (raw is Map && raw['role'] != 'assistant') return;
    _reportUsage(raw is Map ? raw['usage'] : message['usage']);
    final event = message['assistantMessageEvent'];
    if (event is! Map) return;
    final index = _int(event['contentIndex']);
    final id = 'pi-message-$_assistantMessages:$index';
    final delta = event['delta'] is String ? event['delta'] as String : '';
    switch (event['type']) {
      case 'text_start':
        _textLength[id] = 0;
        emit(
          ItemUpserted(
            nextSeq,
            id,
            const AssistantTextItem(''),
            streaming: true,
          ),
        );
      case 'thinking_start':
        _thinking[id] = StringBuffer();
        _thinkingClock[id] = Stopwatch()..start();
        emit(
          ItemUpserted(
            nextSeq,
            id,
            ThinkingItem(text: '', tokens: 0, startedAt: DateTime.now()),
            streaming: true,
          ),
        );
      case 'text_delta':
        final offset = _textLength[id] ?? 0;
        _textLength[id] = offset + delta.length;
        emit(TextDelta(nextSeq, id, offset, delta));
      case 'thinking_delta':
        final buffer = _thinking[id];
        if (buffer == null) return;
        final offset = buffer.length;
        buffer.write(delta);
        emit(TextDelta(nextSeq, id, offset, delta, tokens: buffer.length));
      case 'text_end':
        _textLength.remove(id);
        emit(
          ItemCompleted(
            nextSeq,
            id,
            item: AssistantTextItem(
              '${event['content'] ?? delta}',
              at: DateTime.now(),
            ),
          ),
        );
      case 'thinking_end':
        final buffer = _thinking.remove(id);
        final clock = _thinkingClock.remove(id);
        clock?.stop();
        emit(
          ItemCompleted(
            nextSeq,
            id,
            item: ThinkingItem(
              text: buffer?.toString() ?? '${event['thinking'] ?? delta}',
              tokens: buffer?.length ?? delta.length,
              seconds: math.max(
                1,
                ((clock?.elapsedMilliseconds ?? 0) / 1000).round(),
              ),
            ),
          ),
        );
    }
  }

  void _messageEnd(Map<String, Object?> message) {
    final raw = message['message'];
    if (raw is! Map || raw['role'] != 'assistant') return;
    _recordUsage(raw);
    if (_launchedMode == 'plan' && raw['content'] is List) {
      _turnPlanText = [
        if (_turnPlanText.isNotEmpty) _turnPlanText,
        for (final part in raw['content'] as List)
          if (part is Map && part['type'] == 'text' && part['text'] is String)
            part['text'] as String,
      ].where((text) => text.isNotEmpty).join('\n\n');
    }
    _turnUsage = TurnUsage.merge(_turnUsage, _usage(raw['usage']));
    _reportUsage(raw['usage']);
    if (raw['stopReason'] == 'error') {
      _notice(
        '${raw['errorMessage'] ?? 'Pi model request failed'}',
        NoticeKind.error,
      );
    }
  }

  void _toolStartedEvent(Map<String, Object?> event) {
    final id = '${event['toolCallId']}';
    _tools[id] = event;
    _toolStarted[id] = DateTime.now();
    _trackAgentTask(id, event);
    emit(ItemUpserted(nextSeq, id, _toolItem(id, event, running: true)));
  }

  void _toolUpdatedEvent(Map<String, Object?> event) {
    final id = '${event['toolCallId']}';
    _tools[id] = event;
    emit(ItemUpserted(nextSeq, id, _toolItem(id, event, running: true)));
  }

  void _toolEndedEvent(Map<String, Object?> event) {
    _toolCompleted(
      '${event['toolCallId']}',
      event: event,
      isError: event['isError'] == true,
    );
  }

  void _toolCompleted(
    String id, {
    Map<String, Object?>? event,
    required bool isError,
  }) {
    final tool = {...?_tools[id], ...?event};
    _tools.remove(id);
    _toolStarted.remove(id);
    emit(ItemUpserted(nextSeq, id, _toolItem(id, tool, isError: isError)));
    _completeAgentTask(id, tool, isError: isError);
    if (!isError) {
      _reportFileEdit(id, tool);
      _trackBackgroundTask(id, tool);
    }
  }

  void _reportFileEdit(String id, Map<String, Object?> event) {
    final name = event['toolName'];
    if (name != 'edit' && name != 'write') return;
    final args = event['args'] is Map
        ? (event['args'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final rawPath = args['path'];
    if (rawPath is! String || rawPath.isEmpty) return;
    final result = event['result'];
    final details = result is Map && result['details'] is Map
        ? (result['details'] as Map).cast<String, Object?>()
        : <String, Object?>{};
    final original = details['baocodeOriginal'];
    FileOriginal? before;
    DecodedDiff? diff;
    if (name == 'edit' && details['patch'] is String) {
      final patch = details['patch'] as String;
      diff = decodeUnifiedDiff(rawPath, patch);
      before = OriginalByPatch(patch);
    } else if (original is Map) {
      before = original['exists'] == true
          ? OriginalText(
              original['text'] is String ? original['text'] as String : '',
            )
          : const OriginalText(null);
      final beforeText =
          original['exists'] == true && original['text'] is String
          ? original['text'] as String
          : '';
      if (name == 'write' &&
          args['content'] is String &&
          beforeText.length + (args['content'] as String).length <=
              4 * 1024 * 1024) {
        diff = wholeFileDiff(rawPath, beforeText, args['content'] as String);
      }
    }
    if (before == null && diff == null) {
      if (name == 'write' && args['content'] is String) {
        final content = args['content'] as String;
        final added = content.isEmpty
            ? 0
            : '\n'.allMatches(content).length +
                  (content.endsWith('\n') ? 0 : 1);
        emit(
          FileEdited(
            nextSeq,
            FileChange(
              path: rawPath,
              added: added,
              removed: 0,
              kind: FileChangeKind.modified,
              tracked: false,
            ),
            turnId: _active?.id,
          ),
        );
      }
      return;
    }
    if (diff case final diff?) {
      emit(ItemUpserted(nextSeq, '$id:diff', diff.item));
    }
    emit(
      FileEdited(
        nextSeq,
        FileChange(
          path: rawPath,
          added: diff?.added ?? 0,
          removed: diff?.removed ?? 0,
          kind:
              name == 'write' && original is Map && original['exists'] == false
              ? FileChangeKind.added
              : FileChangeKind.modified,
        ),
        turnId: _active?.id,
        original: before,
      ),
    );
  }

  bool _isAgentTool(String name) {
    final normalized = name.toLowerCase();
    return normalized == 'subagent' ||
        normalized == 'task' ||
        normalized.endsWith('__subagent');
  }

  String _agentDescription(Map<String, Object?> args) {
    final task = args['task'];
    if (task is String && task.trim().isNotEmpty) return task.trim();
    final tasks = args['tasks'];
    if (tasks is List && tasks.isNotEmpty) {
      return '${tasks.length} parallel subagents';
    }
    final chain = args['chain'];
    if (chain is List && chain.isNotEmpty) {
      return '${chain.length}-step subagent chain';
    }
    final agent = args['agent'];
    return agent is String && agent.isNotEmpty ? 'Subagent $agent' : 'Subagent';
  }

  void _trackAgentTask(String toolCallId, Map<String, Object?> event) {
    final name = '${event['toolName'] ?? ''}';
    if (!_isAgentTool(name)) return;
    final rawArgs = event['args'];
    final args = rawArgs is Map
        ? rawArgs.cast<String, Object?>()
        : const <String, Object?>{};
    _tasks[toolCallId] = KernelTask(
      id: toolCallId,
      description: _agentDescription(args),
      kind: KernelTaskKind.agent,
      status: CommandStatus.running,
      startedAt: _toolStarted[toolCallId] ?? DateTime.now(),
      toolUseId: toolCallId,
      background: false,
      stoppable: false,
      summary: 'Running',
    );
    _reportTasks();
  }

  void _completeAgentTask(
    String toolCallId,
    Map<String, Object?> event, {
    required bool isError,
  }) {
    final task = _tasks[toolCallId];
    if (task == null || task.kind != KernelTaskKind.agent) return;
    final output = _toolOutput(event['result']).replaceAll('\n', ' ').trim();
    final summary = output.length > 200
        ? '${output.substring(0, 199)}…'
        : output;
    _tasks[toolCallId] = task.copyWith(
      status: isError ? CommandStatus.failed : CommandStatus.succeeded,
      summary: summary.isEmpty ? (isError ? 'Failed' : 'Completed') : summary,
      stoppable: false,
    );
    _reportTasks();
  }

  void _trackBackgroundTask(String toolCallId, Map<String, Object?> event) {
    if (event['toolName'] != 'baocode_background_bash') return;
    final result = event['result'];
    final details = result is Map && result['details'] is Map
        ? (result['details'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final raw = details['baocodeBackgroundTask'];
    if (raw is! Map) return;
    String? text(String key) => raw[key] is String ? raw[key] as String : null;
    final id = text('id');
    final command = text('command');
    final outputFile = text('outputFile');
    final exitFile = text('exitFile');
    final stopFile = text('stopFile');
    if (id == null ||
        command == null ||
        outputFile == null ||
        exitFile == null ||
        stopFile == null) {
      return;
    }
    final startedAt = DateTime.now();
    _backgroundTasks[id] = _PiBackgroundTask(
      toolCallId: toolCallId,
      outputFile: outputFile,
      exitFile: exitFile,
      stopFile: stopFile,
    );
    _tasks[id] = KernelTask(
      id: id,
      description: command,
      kind: KernelTaskKind.command,
      status: CommandStatus.running,
      startedAt: startedAt,
      toolUseId: toolCallId,
      background: true,
      stoppable: true,
      summary: 'Running',
      outputFile: outputFile,
    );
    emit(
      ItemUpserted(
        nextSeq,
        toolCallId,
        TerminalItem(
          command: command,
          output: '',
          background: true,
          status: CommandStatus.running,
          startedAt: startedAt,
        ),
      ),
    );
    _reportTasks();
    _taskTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_pollTasks());
    });
  }

  void _reportTasks() => emit(TasksReported(nextSeq, [..._tasks.values]));

  Future<void> _pollTasks() async {
    if (_pollingTasks || _backgroundTasks.isEmpty) return;
    final transport = _transport;
    if (transport is! PiTaskHost) return;
    final host = transport as PiTaskHost;
    _pollingTasks = true;
    try {
      for (final entry in [..._backgroundTasks.entries]) {
        final task = _backgroundTasks[entry.key]!;
        final chunk = await host.readTextRange(
          task.outputFile,
          task.offset,
          256 * 1024,
        );
        task.offset = chunk.nextOffset;
        if (chunk.text.isNotEmpty) {
          task.output = '${task.output ?? ''}${chunk.text}';
          if (task.output!.length > 200000) {
            task.output = task.output!.substring(task.output!.length - 200000);
          }
          final shown = task.output!;
          emit(
            ItemUpserted(
              nextSeq,
              task.toolCallId,
              TerminalItem(
                command: _tasks[entry.key]?.description ?? '',
                output: shown,
                background: true,
                status: _tasks[entry.key]?.status ?? CommandStatus.running,
                startedAt: _tasks[entry.key]?.startedAt,
              ),
            ),
          );
        }
        final exit = await host.readTextFile(task.exitFile);
        if (exit == null) {
          final deadline = _stopDeadlines[entry.key];
          if (deadline == null || DateTime.now().isBefore(deadline)) continue;
          _stopDeadlines.remove(entry.key);
          final current = _tasks[entry.key];
          if (current != null) {
            _tasks[entry.key] = current.copyWith(
              status: CommandStatus.failed,
              summary: 'Stop timed out',
              stoppable: false,
            );
          }
          _backgroundTasks.remove(entry.key);
          _reportTasks();
          emit(
            ItemUpserted(
              nextSeq,
              task.toolCallId,
              TerminalItem(
                command: current?.description ?? '',
                output: task.output ?? '',
                background: true,
                status: CommandStatus.failed,
                startedAt: current?.startedAt,
              ),
            ),
          );
          continue;
        }
        _stopDeadlines.remove(entry.key);
        final code = int.tryParse(exit.trim()) ?? 1;
        final current = _tasks[entry.key];
        if (current != null) {
          _tasks[entry.key] = current.copyWith(
            status: code == 0 ? CommandStatus.succeeded : CommandStatus.failed,
            summary: code == 0
                ? 'Completed'
                : task.stopping
                ? 'Stopped'
                : 'Exited with code $code',
          );
        }
        _backgroundTasks.remove(entry.key);
        _reportTasks();
        final finalOutput = task.output ?? '';
        final shown = finalOutput.length > 200000
            ? finalOutput.substring(finalOutput.length - 200000)
            : finalOutput;
        emit(
          ItemUpserted(
            nextSeq,
            task.toolCallId,
            TerminalItem(
              command: current?.description ?? '',
              output: shown,
              background: true,
              status: _tasks[entry.key]?.status ?? CommandStatus.failed,
              startedAt: current?.startedAt,
            ),
          ),
        );
      }
      if (_backgroundTasks.isEmpty) {
        _taskTimer?.cancel();
        _taskTimer = null;
      }
    } on Object {
      _failTasks();
    } finally {
      _pollingTasks = false;
    }
  }

  @override
  void stopTask(String taskId) {
    final task = _backgroundTasks[taskId];
    if (task == null) return;
    final transport = _transport;
    if (transport is! PiTaskHost) return;
    final host = transport as PiTaskHost;
    unawaited(host.writeTextFile(task.stopFile, 'stop'));
    task.stopping = true;
    _stopDeadlines[taskId] = DateTime.now().add(const Duration(seconds: 10));
    final current = _tasks[taskId];
    if (current != null) {
      _tasks[taskId] = current.copyWith(summary: 'Stopping…');
      _reportTasks();
    }
  }

  @override
  void moveToBackground(String toolUseId) {
    final task = _tasks[toolUseId];
    if (task == null || task.kind != KernelTaskKind.agent) return;
    _tasks[toolUseId] = task.copyWith(background: true);
    _reportTasks();
  }

  void _failTasks() {
    _taskTimer?.cancel();
    _taskTimer = null;
    if (_tasks.isEmpty) return;
    var changed = false;
    for (final entry in [..._tasks.entries]) {
      if (entry.value.status != CommandStatus.running) continue;
      _tasks[entry.key] = entry.value.copyWith(
        status: CommandStatus.failed,
        summary: 'Pi stopped',
        stoppable: false,
      );
      final background = _backgroundTasks[entry.key];
      if (background != null) {
        emit(
          ItemUpserted(
            nextSeq,
            background.toolCallId,
            TerminalItem(
              command: entry.value.description,
              output: background.output ?? '',
              background: true,
              status: CommandStatus.failed,
              startedAt: entry.value.startedAt,
            ),
          ),
        );
      }
      changed = true;
    }
    _backgroundTasks.clear();
    _stopDeadlines.clear();
    if (changed) _reportTasks();
  }

  ChatItem _toolItem(
    String id,
    Map<String, Object?> event, {
    bool running = false,
    bool isError = false,
  }) {
    final name = '${event['toolName'] ?? 'tool'}';
    final args = event['args'] is Map
        ? (event['args'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final target = piToolTarget(name, args);
    final output = _toolOutput(event['result']);
    if (ClaudeSdkTools.called(name) case ClaudeSdkTool(
      :final kind,
      :final summary,
      :final files,
    )) {
      final savedFiles = output.isEmpty
          ? const <String>[]
          : files?.call(output);
      final said = args['description'] is String
          ? ('${args['description']}').trim()
          : '';
      return ToolCallItem(
        kind: kind ?? piToolKind(name),
        tool: name,
        callId: id,
        input: args,
        label: said.isEmpty ? null : '',
        target: said.isNotEmpty ? said : summary?.call(args, output) ?? target,
        status: running
            ? ToolStatus.running
            : isError
            ? ToolStatus.failed
            : ToolStatus.succeeded,
        output: output.isEmpty ? null : output,
        imageFiles: savedFiles ?? const [],
      );
    }
    if (name == 'baocode_background_bash') {
      return TerminalItem(
        command: target,
        output: output,
        background: true,
        status: running ? CommandStatus.running : CommandStatus.succeeded,
        startedAt: _toolStarted[id],
      );
    }
    if (name == 'bash' || name == 'powershell') {
      return TerminalItem(
        command: target,
        output: output,
        status: running
            ? CommandStatus.running
            : isError
            ? CommandStatus.failed
            : CommandStatus.succeeded,
        startedAt: _toolStarted[id],
      );
    }
    return ToolCallItem(
      kind: piToolKind(name),
      target: target,
      path: args['path'] is String ? args['path'] as String : null,
      tool: name,
      callId: id,
      input: args,
      status: running
          ? ToolStatus.running
          : isError
          ? ToolStatus.failed
          : ToolStatus.succeeded,
      output: output.isEmpty ? null : output,
    );
  }

  String _toolOutput(Object? result) {
    if (result is String) return result;
    if (result is! Map) return result == null ? '' : jsonEncode(result);
    final content = result['content'];
    if (content is List) {
      return content
          .whereType<Map>()
          .where((part) => part['type'] == 'text' && part['text'] is String)
          .map((part) => part['text'] as String)
          .join('\n');
    }
    return jsonEncode(result);
  }

  TurnUsage? _usage(Object? raw) {
    if (raw is! Map) return null;
    int? number(String key) =>
        raw[key] is num ? (raw[key] as num).toInt() : null;
    final cost = raw['cost'];
    return TurnUsage(
      inputTokens: number('input'),
      outputTokens: number('output'),
      costUsd: cost is Map && cost['total'] is num
          ? (cost['total'] as num).toDouble()
          : null,
    );
  }

  void _reportUsage(Object? raw) {
    if (raw is! Map || raw['totalTokens'] is! num || contextWindow <= 0) return;
    emit(
      UsageReported(
        nextSeq,
        ContextUsage(
          window: contextWindow,
          used: (raw['totalTokens'] as num).toInt(),
        ),
      ),
    );
  }

  // --- Extension UI ----------------------------------------------------------

  void _extensionRequest(Map<String, Object?> event) {
    final id = event['id'] is String ? event['id'] as String : null;
    final method = event['method'];
    if (id == null) return;
    if (method == 'notify') {
      final type = event['notifyType'];
      _notice(
        '${event['message'] ?? ''}',
        type == 'error'
            ? NoticeKind.error
            : type == 'warning'
            ? NoticeKind.warning
            : NoticeKind.info,
      );
      return;
    }
    if (const {
      'setStatus',
      'setTitle',
      'setWidget',
      'set_editor_text',
    }.contains(method)) {
      return;
    }
    final title = '${event['title'] ?? method}';
    final message =
        '${event['message'] ?? event['prefill'] ?? event['placeholder'] ?? ''}';
    final key = '$title\n$message';
    if (method == 'confirm' && _sessionApprovals.contains(key)) {
      _transport?.write({
        'type': 'extension_ui_response',
        'id': id,
        'confirmed': true,
      });
      return;
    }
    final requestId = 'pi-ui:$id';
    late final InteractionRequest request;
    if (method == 'confirm') {
      request = ApprovalRequest(
        id: requestId,
        title: title,
        toolName: 'Pi',
        preview: TextPreview(message),
        alwaysAllowLabel: 'Allow for this session',
      );
    } else if (method == 'select' && event['options'] is List) {
      request = QuestionRequest(
        id: requestId,
        title: title,
        questions: [
          Question(
            prompt: message,
            options: [
              for (final option
                  in event['options'] is List
                      ? event['options'] as List
                      : const <Object?>[])
                QuestionOption('$option'),
            ],
          ),
        ],
      );
    } else {
      request = QuestionRequest(
        id: requestId,
        title: title,
        questions: [Question(prompt: message, options: const [])],
      );
    }
    _interactions[requestId] = (id: id, key: key);
    emit(InteractionRequested(nextSeq, request));
  }

  Future<ApprovalDecision?> _askFromSdk(ApprovalRequest request) {
    final key = switch (request.preview) {
      TextPreview(:final text) => '${request.title}\n$text',
      CommandPreview(:final command, :final description) =>
        '${request.title}\n$command\n$description',
      _ => request.title,
    };
    if (_sessionApprovals.contains(key)) {
      return Future.value(ApprovalDecision.allowAlways);
    }
    final id = 'pi-sdk:${++_requests}';
    final answer = Completer<ApprovalDecision?>();
    _sdkApprovals[id] = answer;
    _sdkApprovalKeys[id] = key;
    emit(
      InteractionRequested(
        nextSeq,
        ApprovalRequest(
          id: id,
          title: request.title,
          toolName: request.toolName,
          reason: request.reason,
          preview: request.preview,
          alwaysAllowLabel: request.alwaysAllowLabel,
        ),
      ),
    );
    return answer.future;
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {
    if (_sdkApprovals.remove(requestId)
        case final Completer<ApprovalDecision?> pending?) {
      if (!pending.isCompleted) {
        final decision = answer is ApprovalAnswer
            ? answer.decision
            : ApprovalDecision.deny;
        if (decision == ApprovalDecision.allowAlways) {
          final key = _sdkApprovalKeys[requestId];
          if (key != null) _sessionApprovals.add(key);
        }
        pending.complete(decision);
      }
      _sdkApprovalKeys.remove(requestId);
      return;
    }
    final interaction = _interactions.remove(requestId);
    if (interaction == null) return;
    emit(InteractionResolved(nextSeq, requestId));
    final response = <String, Object?>{
      'type': 'extension_ui_response',
      'id': interaction.id,
    };
    if (answer case ApprovalAnswer(:final decision)) {
      if (decision == ApprovalDecision.deny) {
        response['cancelled'] = true;
      } else {
        response['confirmed'] = true;
        if (decision == ApprovalDecision.allowAlways) {
          _sessionApprovals.add(interaction.key);
        }
      }
    } else if (answer case QuestionAnswer(:final picks, :final skipped)) {
      if (skipped) {
        response['cancelled'] = true;
      } else {
        response['value'] = picks.expand((pick) => pick).join('\n');
      }
    }
    _transport?.write(response);
  }

  void _notice(String text, NoticeKind kind) {
    if (text.trim().isEmpty) return;
    emit(
      ItemUpserted(
        nextSeq,
        'pi-notice-$nextSeq-${DateTime.now().microsecondsSinceEpoch}',
        NoticeItem(kind, text),
      ),
    );
  }

  // --- Lifecycle -------------------------------------------------------------

  void _transportError(Object error) {
    if (_health.status == KernelHealthStatus.failed) return;
    _setHealth(
      KernelHealth(
        KernelHealthStatus.failed,
        message: 'Pi connection failed',
        detail: '$error',
      ),
    );
    _closeTransport();
    final active = _active;
    if (active != null) _endTurn(active, interrupted: false);
  }

  void _transportDone() {
    _responses.values
        .where((value) => !value.isCompleted)
        .forEach((value) => value.completeError(StateError('Pi stopped')));
    _responses.clear();
    _transport = null;
    _subscription = null;
    if (_disposed || _releasing) return;
    _failTasks();
    if (_health.status != KernelHealthStatus.failed) {
      _setHealth(
        KernelHealth(
          KernelHealthStatus.failed,
          message: 'Pi stopped unexpectedly',
        ),
      );
    }
    final active = _active;
    if (active != null) _endTurn(active, interrupted: false);
  }

  void _closeTransport() {
    _failTasks();
    final transport = _transport;
    final subscription = _subscription;
    _transport = null;
    _subscription = null;
    unawaited(subscription?.cancel() ?? Future.value());
    transport?.close();
  }

  @override
  void release() {
    if (_active != null || _starting != null || _restarting != null) return;
    _releasing = true;
    _closeTransport();
    _setHealth(const KernelHealth(KernelHealthStatus.idle));
  }

  @override
  void restart() {
    if (_active != null) return;
    unawaited(_restart());
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    for (final pending in _sdkApprovals.values) {
      if (!pending.isCompleted) pending.complete(ApprovalDecision.deny);
    }
    _sdkApprovals.clear();
    _sdkApprovalKeys.clear();
    ExtensionSwitches.changes?.removeListener(_switchesChanged);
    _closeTransport();
    closeEvents();
  }
}

class _PiBackgroundTask {
  _PiBackgroundTask({
    required this.toolCallId,
    required this.outputFile,
    required this.exitFile,
    required this.stopFile,
  });

  final String toolCallId;
  final String outputFile;
  final String exitFile;
  final String stopFile;
  String? output;
  int offset = 0;
  bool stopping = false;
}

class PiRpcException implements Exception {
  const PiRpcException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _PiEffort implements ModelSetting {
  _PiEffort(this.kernel);
  final PiKernel kernel;

  @override
  bool get toggle => false;

  @override
  List<KernelOption> optionsFor(String model) =>
      kernel._efforts[model] ??
      [
        for (final level in PiKernel._thinkingLevels)
          KernelOption(
            level,
            _effortLabel(level),
            Icons.psychology_outlined,
            '',
          ),
      ];

  @override
  String? get selected =>
      kernel._selectedEfforts[kernel.model.selected ?? ''] ?? 'off';

  @override
  String? selectedFor(String model) => kernel._selectedEfforts[model] ?? 'off';

  @override
  void select(String model, String id) => kernel._selectEffort(model, id);
}

String _effortLabel(String level) => switch (level) {
  'off' => 'Off',
  'minimal' => 'Minimal',
  'low' => 'Low',
  'medium' => 'Medium',
  'high' => 'High',
  'xhigh' => 'Extra high',
  'max' => 'Max',
  _ => level,
};

int _int(Object? value) => value is num ? value.toInt() : 0;
