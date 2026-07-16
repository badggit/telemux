import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/terminal/guarded_streaming_terminal.dart';
import 'package:telemux/services/terminal/terminal_stream_bridge.dart';
import 'package:xterm/xterm.dart' show Terminal;

/// Bounded scrollback for the live streaming terminal. It is in-memory only and
/// is never persisted, so terminal payload cannot leak onto disk.
const int kStreamingMaxScrollbackLines = 2000;

// Debounce window for viewport resizes so a flurry of layout changes collapses
// into a single SIGWINCH to the remote PTY.
const Duration _kResizeDebounce = Duration(milliseconds: 150);

// Local navigation gets a brief chance to let a remote tmux wrapper run its
// EXIT cleanup without making the route wait indefinitely after transport loss.
const Duration _kForegroundCloseWait = Duration(milliseconds: 500);

// A detached command wrapper may never report completion after its PTY closes.
// Keep a later Live open serialized briefly, then release only the local gate;
// the remote process can still finish independently at any later time.
const Duration _kCommandWrapperGateReleaseDeadline = Duration(seconds: 2);

enum StreamingTerminalStatus { idle, connecting, streaming, closed, failure }

enum StreamingTerminalCloseOutcome { completed, timedOut }

/// Describes whether the current PTY is a foreground-only shell or a
/// pane-targeted Live terminal that may be retained by an authorized owner.
enum StreamingTerminalSessionMode { plainShell, paneLive }

enum StreamingTerminalOpenOutcomeKind { opened, failed, interrupted }

/// Safe categories for an interruption. These values deliberately contain no
/// host, command, pane, payload, or raw exception details.
enum StreamingTerminalInterruptionKind {
  openFailed,
  outputFailed,
  sessionCompleted,
  sessionFailed,
  lifecycleBackground,
  explicitClose,
  superseded,
}

/// A sanitized stream interruption that a later supervisor can classify
/// without retaining an error object from the SSH or terminal layers.
final class StreamingTerminalInterruption {
  const StreamingTerminalInterruption({
    required this.kind,
    required this.isRecoverable,
    this.failureKind,
  });

  final StreamingTerminalInterruptionKind kind;
  final bool isRecoverable;
  final SshInteractiveFailureKind? failureKind;

  @override
  bool operator ==(Object other) {
    return other is StreamingTerminalInterruption &&
        other.kind == kind &&
        other.isRecoverable == isRecoverable &&
        other.failureKind == failureKind;
  }

  @override
  int get hashCode => Object.hash(kind, isRecoverable, failureKind);

  @override
  String toString() {
    final SshInteractiveFailureKind? safeFailureKind = failureKind;
    if (safeFailureKind == null) {
      return 'StreamingTerminalInterruption(${kind.name})';
    }

    return 'StreamingTerminalInterruption('
        '${kind.name}, ${safeFailureKind.name})';
  }
}

/// Typed result of an open attempt. Stream failures that happen after a
/// successful open are published through [StreamingTerminalState.interruption].
final class StreamingTerminalOpenOutcome {
  const StreamingTerminalOpenOutcome.opened({
    required this.generation,
    required this.sessionMode,
  }) : kind = StreamingTerminalOpenOutcomeKind.opened,
       failureKind = null,
       interruption = null;

  StreamingTerminalOpenOutcome.failed({
    required this.generation,
    required this.sessionMode,
    required SshInteractiveFailureKind failureKind,
  }) : kind = StreamingTerminalOpenOutcomeKind.failed,
       failureKind = failureKind,
       interruption = StreamingTerminalInterruption(
         kind: StreamingTerminalInterruptionKind.openFailed,
         isRecoverable: true,
         failureKind: failureKind,
       );

  const StreamingTerminalOpenOutcome.interrupted({
    required this.generation,
    required this.sessionMode,
  }) : kind = StreamingTerminalOpenOutcomeKind.interrupted,
       failureKind = null,
       interruption = const StreamingTerminalInterruption(
         kind: StreamingTerminalInterruptionKind.superseded,
         isRecoverable: false,
       );

  final StreamingTerminalOpenOutcomeKind kind;
  final int generation;
  final StreamingTerminalSessionMode sessionMode;
  final SshInteractiveFailureKind? failureKind;
  final StreamingTerminalInterruption? interruption;

  bool get isRecoverable => interruption?.isRecoverable ?? false;

  @override
  String toString() {
    final SshInteractiveFailureKind? safeFailureKind = failureKind;
    if (safeFailureKind == null) {
      return 'StreamingTerminalOpenOutcome(${kind.name}, $generation)';
    }

    return 'StreamingTerminalOpenOutcome('
        '${kind.name}, $generation, ${safeFailureKind.name})';
  }
}

/// Small value type describing the streaming session lifecycle. The xterm
/// [Terminal] engine is intentionally NOT part of this state: it changes on
/// every byte and is exposed by reference so the widget rebuilds only on a
/// status change.
final class StreamingTerminalState {
  const StreamingTerminalState({
    required this.status,
    this.failureKind,
    this.sessionMode,
    this.interruption,
    this.generation = 0,
  });

  final StreamingTerminalStatus status;

  // Set only when [status] is [StreamingTerminalStatus.failure]; carries just
  // the sanitized enum, never a host, session, or terminal payload.
  final SshInteractiveFailureKind? failureKind;

  /// The source intent retained through terminal close/failure transitions.
  final StreamingTerminalSessionMode? sessionMode;

  /// The latest safe interruption category, or null while an engine is healthy.
  final StreamingTerminalInterruption? interruption;

  /// Monotonic token for the engine/session ownership boundary.
  final int generation;

  StreamingTerminalState copyWith({
    StreamingTerminalStatus? status,
    Object? failureKind = _unsetFailureKind,
    Object? sessionMode = _unsetSessionMode,
    Object? interruption = _unsetInterruption,
    int? generation,
  }) {
    return StreamingTerminalState(
      status: status ?? this.status,
      failureKind: identical(failureKind, _unsetFailureKind)
          ? this.failureKind
          : failureKind as SshInteractiveFailureKind?,
      sessionMode: identical(sessionMode, _unsetSessionMode)
          ? this.sessionMode
          : sessionMode as StreamingTerminalSessionMode?,
      interruption: identical(interruption, _unsetInterruption)
          ? this.interruption
          : interruption as StreamingTerminalInterruption?,
      generation: generation ?? this.generation,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is StreamingTerminalState &&
        other.status == status &&
        other.failureKind == failureKind &&
        other.sessionMode == sessionMode &&
        other.interruption == interruption &&
        other.generation == generation;
  }

  @override
  int get hashCode =>
      Object.hash(status, failureKind, sessionMode, interruption, generation);

  @override
  String toString() {
    final SshInteractiveFailureKind? kind = failureKind;
    final StreamingTerminalSessionMode? mode = sessionMode;
    if (kind == null) {
      return 'StreamingTerminalState('
          '${status.name}, $generation, ${mode?.name ?? 'none'})';
    }

    return 'StreamingTerminalState('
        '${status.name}, $generation, ${mode?.name ?? 'none'}, ${kind.name})';
  }
}

const Object _unsetFailureKind = Object();
const Object _unsetSessionMode = Object();
const Object _unsetInterruption = Object();

final NotifierProvider<StreamingTerminalController, StreamingTerminalState>
streamingTerminalProvider =
    NotifierProvider<StreamingTerminalController, StreamingTerminalState>(
      StreamingTerminalController.new,
    );

/// Owns the interactive PTY stream and the xterm engine that renders it.
///
/// Every asynchronous callback is gated by a monotonic generation token that is
/// bumped whenever the target changes (open, dispose, or lifecycle close). A
/// superseded stream, resize timer, or completion callback therefore no-ops
/// instead of mutating a newer session's state or terminal.
final class StreamingTerminalController
    extends Notifier<StreamingTerminalState> {
  final TerminalStreamBridge _bridge = TerminalStreamBridge();
  Terminal? _terminal;
  SshShellSession? _session;
  StreamSubscription<Uint8List>? _outputSubscription;
  Timer? _resizeTimer;
  bool _activeSessionIsCommandWrapper = false;
  StreamingTerminalSessionMode? _activeSessionMode;
  _CommandWrapperCompletion? _activeCommandCompletion;
  _CommandWrapperCompletion? _pendingCommandCompletion;
  Future<StreamingTerminalCloseOutcome>? _explicitCloseFuture;
  int? _explicitCloseGeneration;
  int _generation = 0;
  int _rootCapabilityGeneration = 0;
  (int, int)? _latestViewportSize;
  (int, int)? _lastAppliedViewportSize;
  bool _rootAccessAllowed = true;
  bool _disposed = false;

  /// Current ownership token for the active engine/session boundary.
  int get generation => _generation;

  /// Applies the app-wide unlock capability to all remote terminal side
  /// effects owned by this controller.
  void setRootAccessAllowed(bool allowed) {
    if (_rootAccessAllowed == allowed) {
      return;
    }

    _rootAccessAllowed = allowed;
    _rootCapabilityGeneration += 1;
    _resizeTimer?.cancel();
    _resizeTimer = null;
    if (allowed) {
      final Terminal? engine = _terminal;
      if (engine != null) {
        _bindTerminalOutput(
          engine,
          generation: _generation,
          rootCapabilityGeneration: _rootCapabilityGeneration,
        );
      }
      _scheduleLatestViewportResize();
    }
  }

  /// The current xterm engine, exposed by reference. Every session open gets a
  /// fresh engine so remote modes and scrollback cannot cross PTY boundaries.
  Terminal get terminal =>
      _terminal ??= _createTerminal(generation: _generation);

  @override
  StreamingTerminalState build() {
    _disposed = false;
    _terminal ??= _createTerminal(generation: _generation);
    ref.onDispose(() {
      _disposed = true;
      unawaited(disposeSession());
    });

    return const StreamingTerminalState(status: StreamingTerminalStatus.idle);
  }

  Future<StreamingTerminalOpenOutcome> openShell(
    SshInteractiveClient client, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return _open(
      (SshPtyConfig config) => client.openShell(pty: config),
      pty,
      isCommandWrapper: false,
      sessionMode: StreamingTerminalSessionMode.plainShell,
    );
  }

  // Opens a PTY-backed command (e.g. `tmux attach`) instead of a login shell.
  // Shares the whole lifecycle (generation guard, output subscription, resize)
  // with [openShell] — only the session factory differs.
  Future<StreamingTerminalOpenOutcome> openCommand(
    SshInteractiveClient client,
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return _open(
      (SshPtyConfig config) => client.openCommand(command, pty: config),
      pty,
      isCommandWrapper: true,
      sessionMode: StreamingTerminalSessionMode.paneLive,
    );
  }

  Future<StreamingTerminalOpenOutcome> _open(
    Future<SshShellSession> Function(SshPtyConfig pty) openSession,
    SshPtyConfig pty, {
    required bool isCommandWrapper,
    required StreamingTerminalSessionMode sessionMode,
  }) async {
    final int rootCapabilityGeneration = _rootCapabilityGeneration;
    if (_disposed || !_hasRootOpenCapability(rootCapabilityGeneration)) {
      return StreamingTerminalOpenOutcome.interrupted(
        generation: _generation,
        sessionMode: sessionMode,
      );
    }

    _beginDetachedCleanup(_detachSession());
    _explicitCloseFuture = null;
    _explicitCloseGeneration = null;
    final _CommandWrapperCompletion? previousCommandCompletion =
        _pendingCommandCompletion;
    final _CommandWrapperCompletion? commandCompletion = isCommandWrapper
        ? _CommandWrapperCompletion()
        : null;
    if (commandCompletion != null) {
      _pendingCommandCompletion = commandCompletion;
    }
    final int generation = _generation;
    final Terminal engine = _createTerminal(generation: generation);
    _terminal = engine;
    _publishState(StreamingTerminalStatus.connecting, sessionMode: sessionMode);

    if (previousCommandCompletion != null && isCommandWrapper) {
      await previousCommandCompletion.done;
    }
    if (_disposed || !_hasRootOpenCapability(rootCapabilityGeneration)) {
      _completeCommandCompletion(commandCompletion);
      return StreamingTerminalOpenOutcome.interrupted(
        generation: generation,
        sessionMode: sessionMode,
      );
    }
    if (!_isCurrentEngine(generation, engine) ||
        !_hasRootOpenCapability(rootCapabilityGeneration)) {
      _completeCommandCompletion(commandCompletion);
      return StreamingTerminalOpenOutcome.interrupted(
        generation: generation,
        sessionMode: sessionMode,
      );
    }

    final SshShellSession session;
    try {
      session = await openSession(pty);
    } on SshInteractiveException catch (error) {
      if (_isCurrent(generation)) {
        _publishState(
          StreamingTerminalStatus.failure,
          sessionMode: sessionMode,
          failureKind: error.kind,
          interruption: StreamingTerminalInterruption(
            kind: StreamingTerminalInterruptionKind.openFailed,
            isRecoverable: true,
            failureKind: error.kind,
          ),
        );
      }
      _completeCommandCompletion(commandCompletion);
      if (_isCurrent(generation)) {
        return StreamingTerminalOpenOutcome.failed(
          generation: generation,
          sessionMode: sessionMode,
          failureKind: error.kind,
        );
      }
      return StreamingTerminalOpenOutcome.interrupted(
        generation: generation,
        sessionMode: sessionMode,
      );
    } on Object {
      if (_isCurrent(generation)) {
        _publishState(
          StreamingTerminalStatus.failure,
          sessionMode: sessionMode,
          failureKind: SshInteractiveFailureKind.ptyOpenFailed,
          interruption: const StreamingTerminalInterruption(
            kind: StreamingTerminalInterruptionKind.openFailed,
            isRecoverable: true,
            failureKind: SshInteractiveFailureKind.ptyOpenFailed,
          ),
        );
      }
      _completeCommandCompletion(commandCompletion);
      if (_isCurrent(generation)) {
        return StreamingTerminalOpenOutcome.failed(
          generation: generation,
          sessionMode: sessionMode,
          failureKind: SshInteractiveFailureKind.ptyOpenFailed,
        );
      }
      return StreamingTerminalOpenOutcome.interrupted(
        generation: generation,
        sessionMode: sessionMode,
      );
    }

    // A dispose/open/lifecycle-close superseded this open while awaiting; the
    // freshly opened session is now an orphan and must be closed.
    if (!_isCurrentEngine(generation, engine) ||
        !_hasRootOpenCapability(rootCapabilityGeneration)) {
      final _DetachedStreamingCleanup cleanup = _beginDetachedCleanup(
        _DetachedStreamingSession(
          subscription: null,
          session: session,
          isCommandWrapper: isCommandWrapper,
          sessionMode: sessionMode,
          commandCompletion: commandCompletion,
        ),
      );
      unawaited(cleanup.localTeardown);
      return StreamingTerminalOpenOutcome.interrupted(
        generation: generation,
        sessionMode: sessionMode,
      );
    }

    _session = session;
    _activeSessionIsCommandWrapper = isCommandWrapper;
    _activeSessionMode = sessionMode;
    _activeCommandCompletion = commandCompletion;
    final StreamSubscription<Uint8List> subscription = session.output.listen(
      (Uint8List chunk) {
        if (!_isCurrentEngine(generation, engine)) {
          return;
        }
        engine.write(_bridge.decode(chunk));
      },
      onError: (Object error) {
        _finishCurrentSession(
          generation,
          engine,
          status: StreamingTerminalStatus.failure,
          failureKind: SshInteractiveFailureKind.readFailed,
          interruption: const StreamingTerminalInterruption(
            kind: StreamingTerminalInterruptionKind.outputFailed,
            isRecoverable: true,
            failureKind: SshInteractiveFailureKind.readFailed,
          ),
        );
      },
      onDone: () {
        _finishCurrentSession(
          generation,
          engine,
          status: StreamingTerminalStatus.closed,
          interruption: const StreamingTerminalInterruption(
            kind: StreamingTerminalInterruptionKind.sessionCompleted,
            isRecoverable: false,
          ),
        );
      },
      cancelOnError: false,
    );
    if (!_isCurrentEngine(generation, engine)) {
      await _cancelSubscriptionQuietly(subscription);
      return StreamingTerminalOpenOutcome.interrupted(
        generation: generation,
        sessionMode: sessionMode,
      );
    }
    _outputSubscription = subscription;
    unawaited(_watchSessionDone(session, generation, engine));

    // Streaming reflects a successful open, not the first received byte.
    if (_isCurrentEngine(generation, engine)) {
      _publishState(
        StreamingTerminalStatus.streaming,
        sessionMode: sessionMode,
      );
      return StreamingTerminalOpenOutcome.opened(
        generation: generation,
        sessionMode: sessionMode,
      );
    }

    return StreamingTerminalOpenOutcome.interrupted(
      generation: generation,
      sessionMode: sessionMode,
    );
  }

  void resizeViewport(int cols, int rows) {
    if (_disposed || cols <= 0 || rows <= 0) {
      return;
    }

    _latestViewportSize = (cols, rows);
    if (!_rootAccessAllowed) {
      return;
    }
    _scheduleLatestViewportResize();
  }

  /// Applies lifecycle policy without deciding whether a supervisor should
  /// retry. Only an authorized pane Live owner may keep its current objects.
  void handleLifecycle(
    AppLifecycleState lifecycle, {
    required bool keepPaneLiveAlive,
  }) {
    if (!_isRealBackgroundState(lifecycle)) {
      return;
    }
    if (keepPaneLiveAlive &&
        _activeSessionMode == StreamingTerminalSessionMode.paneLive) {
      return;
    }

    _closeForInterruption(
      const StreamingTerminalInterruption(
        kind: StreamingTerminalInterruptionKind.lifecycleBackground,
        isRecoverable: false,
      ),
    );
  }

  // Compatibility path for current foreground-only screen ownership. A later
  // pane Live supervisor can opt into continuity through [handleLifecycle].
  void handleAppLifecycle(AppLifecycleState lifecycle) {
    handleLifecycle(lifecycle, keepPaneLiveAlive: false);
  }

  Future<void> disposeSession() async {
    final _DetachedStreamingCleanup cleanup = _beginDetachedCleanup(
      _detachSession(),
    );
    await cleanup.localTeardown;
  }

  /// Explicit user intent has one close operation per generation. Repeated
  /// Back/dispose requests share the same bounded command-wrapper wait.
  Future<StreamingTerminalCloseOutcome> closeExplicitly() {
    final Future<StreamingTerminalCloseOutcome>? activeClose =
        _explicitCloseFuture;
    if (_explicitCloseGeneration == _generation && activeClose != null) {
      return activeClose;
    }

    final _DetachedStreamingSession detached = _detachSession();
    _beginDetachedCleanup(detached);
    final Future<StreamingTerminalCloseOutcome> closing =
        _waitForCommandCompletion(
          _pendingCommandCompletion,
          _kForegroundCloseWait,
        );
    _explicitCloseGeneration = _generation;
    _explicitCloseFuture = closing;
    _publishState(
      StreamingTerminalStatus.closed,
      sessionMode: detached.sessionMode,
      interruption: const StreamingTerminalInterruption(
        kind: StreamingTerminalInterruptionKind.explicitClose,
        isRecoverable: false,
      ),
    );
    return closing;
  }

  Future<StreamingTerminalCloseOutcome> closeForNavigation() {
    return closeExplicitly();
  }

  // The engine is the only place remote bytes are parsed, so it is the only
  // place the hostile-output guard can sit. Every session gets a guarded one.
  Terminal _createTerminal({required int generation}) {
    late final Terminal engine;
    engine = GuardedStreamingTerminal(
      maxLines: kStreamingMaxScrollbackLines,
      onResize: (int width, int height, int pixelWidth, int pixelHeight) {
        if (!_isCurrentEngine(generation, engine)) {
          return;
        }
        _onEngineResize(width, height);
      },
    );
    _bindTerminalOutput(
      engine,
      generation: generation,
      rootCapabilityGeneration: _rootCapabilityGeneration,
    );
    return engine;
  }

  // Each callback carries the unlock capability that installed it, so a delayed
  // IME event cannot regain write access after a later biometric unlock.
  void _bindTerminalOutput(
    Terminal engine, {
    required int generation,
    required int rootCapabilityGeneration,
  }) {
    engine.onOutput = (String data) {
      if (!_isCurrentEngine(generation, engine) ||
          !_hasRootOpenCapability(rootCapabilityGeneration)) {
        return;
      }
      final SshShellSession? session = _session;
      if (session == null ||
          !_isCurrentEngine(generation, engine) ||
          !_hasRootOpenCapability(rootCapabilityGeneration)) {
        return;
      }
      session.write(TerminalStreamBridge.encode(data));
    };
  }

  _DetachedStreamingSession _detachSession() {
    _generation += 1;

    final StreamSubscription<Uint8List>? subscription = _outputSubscription;
    final SshShellSession? session = _session;
    final Terminal? engine = _terminal;
    final bool isCommandWrapper = _activeSessionIsCommandWrapper;
    final StreamingTerminalSessionMode? sessionMode = _activeSessionMode;
    final _CommandWrapperCompletion? commandCompletion =
        _activeCommandCompletion;
    _outputSubscription = null;
    _session = null;
    _terminal = null;
    _activeSessionIsCommandWrapper = false;
    _activeSessionMode = null;
    _activeCommandCompletion = null;
    _lastAppliedViewportSize = null;

    _resizeTimer?.cancel();
    _resizeTimer = null;
    _bridge.reset();

    if (engine != null) {
      engine.onOutput = null;
      engine.onResize = null;
    }

    return _DetachedStreamingSession(
      subscription: subscription,
      session: session,
      isCommandWrapper: isCommandWrapper,
      sessionMode: sessionMode,
      commandCompletion: commandCompletion,
    );
  }

  _DetachedStreamingCleanup _beginDetachedCleanup(
    _DetachedStreamingSession detached,
  ) {
    final List<Future<void>> operations = <Future<void>>[];
    final StreamSubscription<Uint8List>? subscription = detached.subscription;
    if (subscription != null) {
      operations.add(_cancelSubscriptionQuietly(subscription));
    }
    final SshShellSession? session = detached.session;
    if (session != null) {
      operations.add(_closeSessionQuietly(session));
    }
    final Future<void>? remoteDone =
        session != null && detached.isCommandWrapper
        ? _observeSessionDoneQuietly(session)
        : null;
    final _DetachedStreamingCleanup cleanup = _DetachedStreamingCleanup(
      localTeardown: Future.wait<void>(operations),
    );
    final _CommandWrapperCompletion? detachedCommandCompletion =
        detached.commandCompletion;
    final _CommandWrapperCompletion? commandCompletion =
        detachedCommandCompletion ?? _pendingCommandCompletion;
    if (commandCompletion != null) {
      commandCompletion.scheduleLocalRelease(
        _kCommandWrapperGateReleaseDeadline,
        () => _completeCommandCompletion(commandCompletion),
      );
    }
    if (detachedCommandCompletion != null && remoteDone != null) {
      unawaited(
        _completeCommandCompletionWhenDone(
          detachedCommandCompletion,
          remoteDone,
        ),
      );
    }

    return cleanup;
  }

  Future<StreamingTerminalCloseOutcome> _waitForCommandCompletion(
    _CommandWrapperCompletion? commandCompletion,
    Duration limit,
  ) async {
    if (commandCompletion == null) {
      return StreamingTerminalCloseOutcome.completed;
    }

    try {
      await commandCompletion.done.timeout(limit);
      return StreamingTerminalCloseOutcome.completed;
    } on TimeoutException {
      return StreamingTerminalCloseOutcome.timedOut;
    }
  }

  Future<void> _observeSessionDoneQuietly(SshShellSession session) async {
    try {
      await session.done;
    } on Object {
      return;
    }
  }

  Future<void> _completeCommandCompletionWhenDone(
    _CommandWrapperCompletion commandCompletion,
    Future<void> remoteDone,
  ) async {
    await remoteDone;
    _completeCommandCompletion(commandCompletion);
  }

  void _completeCommandCompletion(
    _CommandWrapperCompletion? commandCompletion,
  ) {
    if (commandCompletion == null) {
      return;
    }

    commandCompletion.complete();
    if (identical(_pendingCommandCompletion, commandCompletion)) {
      _pendingCommandCompletion = null;
    }
  }

  Future<void> _cancelSubscriptionQuietly(
    StreamSubscription<Uint8List> subscription,
  ) async {
    try {
      await subscription.cancel();
    } on Object {
      return;
    }
  }

  void _finishCurrentSession(
    int generation,
    Terminal engine, {
    required StreamingTerminalStatus status,
    SshInteractiveFailureKind? failureKind,
    required StreamingTerminalInterruption interruption,
  }) {
    if (!_isCurrentEngine(generation, engine)) {
      return;
    }
    final StreamingTerminalSessionMode? sessionMode = _activeSessionMode;
    final _DetachedStreamingCleanup cleanup = _beginDetachedCleanup(
      _detachSession(),
    );
    _publishState(
      status,
      sessionMode: sessionMode,
      failureKind: failureKind,
      interruption: interruption,
    );
    unawaited(cleanup.localTeardown);
  }

  void _closeForInterruption(StreamingTerminalInterruption interruption) {
    if (_disposed) {
      return;
    }
    final _DetachedStreamingSession detached = _detachSession();
    final _DetachedStreamingCleanup cleanup = _beginDetachedCleanup(detached);
    _explicitCloseFuture = null;
    _explicitCloseGeneration = null;
    _publishState(
      StreamingTerminalStatus.closed,
      sessionMode: detached.sessionMode,
      interruption: interruption,
    );
    unawaited(cleanup.localTeardown);
  }

  void _publishState(
    StreamingTerminalStatus status, {
    StreamingTerminalSessionMode? sessionMode,
    SshInteractiveFailureKind? failureKind,
    StreamingTerminalInterruption? interruption,
  }) {
    state = StreamingTerminalState(
      status: status,
      sessionMode: sessionMode,
      failureKind: failureKind,
      interruption: interruption,
      generation: _generation,
    );
  }

  bool _isCurrentEngine(int generation, Terminal engine) {
    return _isCurrent(generation) && identical(_terminal, engine);
  }

  // The engine reports its own resize (e.g. the widget relaid out); funnel it
  // through the same debounced path as an explicit viewport resize.
  void _onEngineResize(int cols, int rows) {
    resizeViewport(cols, rows);
  }

  void _scheduleLatestViewportResize() {
    final (int, int)? viewportSize = _latestViewportSize;
    if (!_rootAccessAllowed || viewportSize == null) {
      return;
    }

    final int generation = _generation;
    final int rootCapabilityGeneration = _rootCapabilityGeneration;
    _resizeTimer?.cancel();
    _resizeTimer = Timer(_kResizeDebounce, () {
      _resizeTimer = null;
      if (!_isCurrent(generation) ||
          !_hasRootOpenCapability(rootCapabilityGeneration) ||
          _latestViewportSize != viewportSize ||
          _lastAppliedViewportSize == viewportSize) {
        return;
      }
      final SshShellSession? session = _session;
      if (session == null) {
        return;
      }
      _lastAppliedViewportSize = viewportSize;
      session.resize(viewportSize.$1, viewportSize.$2);
    });
  }

  Future<void> _watchSessionDone(
    SshShellSession session,
    int generation,
    Terminal engine,
  ) async {
    try {
      await session.done;
    } on Object {
      _finishCurrentSession(
        generation,
        engine,
        status: StreamingTerminalStatus.failure,
        failureKind: SshInteractiveFailureKind.readFailed,
        interruption: const StreamingTerminalInterruption(
          kind: StreamingTerminalInterruptionKind.sessionFailed,
          isRecoverable: true,
          failureKind: SshInteractiveFailureKind.readFailed,
        ),
      );
      return;
    }

    _finishCurrentSession(
      generation,
      engine,
      status: StreamingTerminalStatus.closed,
      interruption: const StreamingTerminalInterruption(
        kind: StreamingTerminalInterruptionKind.sessionCompleted,
        isRecoverable: false,
      ),
    );
  }

  Future<void> _closeSessionQuietly(SshShellSession session) async {
    try {
      await session.close();
    } on Object {
      return;
    }
  }

  bool _isCurrent(int generation) {
    return !_disposed && generation == _generation;
  }

  bool _hasRootOpenCapability(int capabilityGeneration) {
    return _rootAccessAllowed &&
        capabilityGeneration == _rootCapabilityGeneration;
  }

  bool _isRealBackgroundState(AppLifecycleState lifecycle) {
    return lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.detached ||
        lifecycle == AppLifecycleState.hidden;
  }
}

final class _DetachedStreamingSession {
  const _DetachedStreamingSession({
    required this.subscription,
    required this.session,
    required this.isCommandWrapper,
    required this.sessionMode,
    required this.commandCompletion,
  });

  final StreamSubscription<Uint8List>? subscription;
  final SshShellSession? session;
  final bool isCommandWrapper;
  final StreamingTerminalSessionMode? sessionMode;
  final _CommandWrapperCompletion? commandCompletion;
}

final class _DetachedStreamingCleanup {
  const _DetachedStreamingCleanup({required this.localTeardown});

  final Future<void> localTeardown;
}

final class _CommandWrapperCompletion {
  final Completer<void> _done = Completer<void>();
  Timer? _localReleaseTimer;

  Future<void> get done => _done.future;

  void scheduleLocalRelease(Duration delay, void Function() release) {
    if (_done.isCompleted || _localReleaseTimer != null) {
      return;
    }

    _localReleaseTimer = Timer(delay, () {
      _localReleaseTimer = null;
      release();
    });
  }

  void complete() {
    _localReleaseTimer?.cancel();
    _localReleaseTimer = null;
    if (!_done.isCompleted) {
      _done.complete();
    }
  }
}
