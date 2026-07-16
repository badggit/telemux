import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/active_live_terminal_intent.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/streaming_terminal_provider.dart';
import 'package:telemux/providers/terminal_resume_provider.dart';
import 'package:telemux/services/platform/method_channel_terminal_foreground_service.dart';
import 'package:telemux/services/platform/terminal_foreground_service.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';

final Provider<TerminalForegroundService>
activeTerminalForegroundServiceProvider = Provider<TerminalForegroundService>(
  (Ref ref) => MethodChannelTerminalForegroundService(),
);

final Provider<TerminalResumeRepository>
activeTerminalResumeRepositoryProvider = Provider<TerminalResumeRepository>(
  (Ref ref) => ref.watch(terminalResumeRepositoryProvider),
);

typedef ActiveTerminalSupervisorClock = DateTime Function();

final Provider<ActiveTerminalSupervisorClock>
activeTerminalSupervisorClockProvider = Provider<ActiveTerminalSupervisorClock>(
  (Ref ref) => DateTime.now,
);

final Provider<ActiveTerminalSupervisorRetryPolicy>
activeTerminalSupervisorRetryPolicyProvider =
    Provider<ActiveTerminalSupervisorRetryPolicy>(
      (Ref ref) => const ActiveTerminalSupervisorRetryPolicy(),
    );

final Provider<ActiveLiveTerminalProfileResolver>
activeLiveTerminalProfileResolverProvider =
    Provider<ActiveLiveTerminalProfileResolver>((Ref ref) {
      return _ConnectionProfilesLiveTerminalProfileResolver(ref);
    });

final Provider<ActiveLiveTerminalConnectionPort>
activeTerminalConnectionPortProvider =
    Provider<ActiveLiveTerminalConnectionPort>((Ref ref) {
      return _RiverpodActiveLiveTerminalConnectionPort(
        ref: ref,
        profiles: ref.watch(activeLiveTerminalProfileResolverProvider),
      );
    });

final Provider<ActiveLiveTerminalStreamingPort>
activeTerminalStreamingPortProvider = Provider<ActiveLiveTerminalStreamingPort>(
  (Ref ref) {
    return _RiverpodActiveLiveTerminalStreamingPort(ref);
  },
);

final NotifierProvider<
  ActiveTerminalSupervisorController,
  ActiveTerminalSupervisorState
>
activeTerminalSupervisorProvider =
    NotifierProvider<
      ActiveTerminalSupervisorController,
      ActiveTerminalSupervisorState
    >(ActiveTerminalSupervisorController.new);

/// Maps an opaque stored profile reference to a profile only when a recovery
/// needs a new authenticated connection. No profile fields are retained by the
/// supervisor state.
abstract interface class ActiveLiveTerminalProfileResolver {
  Future<ConnectionProfile?> resolve(String profileReference);
}

/// Narrow stream boundary so the supervisor cannot handle a raw SSH client.
abstract interface class ActiveLiveTerminalStreamingPort {
  Stream<ActiveLiveTerminalStreamEvent> get events;

  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  );

  void handleLifecycle(AppLifecycleState state, {required bool keepAlive});

  Future<void> close();
}

enum ActiveLiveTerminalStreamOpenResult { opened, unavailable, failed }

enum ActiveLiveTerminalStreamInterruption { recoverable, terminal }

final class ActiveLiveTerminalStreamEvent {
  const ActiveLiveTerminalStreamEvent.interrupted(this.interruption);

  final ActiveLiveTerminalStreamInterruption interruption;
}

/// Narrow recovery boundary. The active-connection provider owns target
/// validation, trusted-host checks and every SSH client instance.
abstract interface class ActiveLiveTerminalConnectionPort {
  Future<ActiveLiveTerminalConnectionRecoveryResult> recover(
    String profileReference,
  );
}

enum ActiveLiveTerminalConnectionRecoveryResult {
  recovered,
  profileMissing,
  hostKeyApproval,
  targetRejected,
  authenticationFailed,
  failed,
  superseded,
}

enum ActiveTerminalSupervisorStatus {
  idle,
  opening,
  activeForeground,
  activeBackground,
  recovering,
  awaitingRetry,
  closing,
}

enum ActiveTerminalSupervisorFailureKind {
  streamUnavailable,
  connectionUnavailable,
  retryExhausted,
  hostKeyApproval,
  targetUnavailable,
  authenticationFailed,
}

enum ActiveTerminalSupervisorExitReason {
  backToWorkspace,
  switchToCapture,
  disconnect,
  profileReplacement,
  taskRemoved,
}

/// Retains only safe lifecycle category and ownership metadata. In particular,
/// it never includes profile, tmux id, display labels, error objects or bytes.
final class ActiveTerminalSupervisorState {
  const ActiveTerminalSupervisorState({
    required this.status,
    required this.generation,
    this.failureKind,
    this.isForegroundOnly = false,
  });

  const ActiveTerminalSupervisorState.idle()
    : status = ActiveTerminalSupervisorStatus.idle,
      generation = 0,
      failureKind = null,
      isForegroundOnly = false;

  final ActiveTerminalSupervisorStatus status;
  final int generation;
  final ActiveTerminalSupervisorFailureKind? failureKind;
  final bool isForegroundOnly;

  bool get canRetry => status == ActiveTerminalSupervisorStatus.awaitingRetry;

  @override
  bool operator ==(Object other) {
    return other is ActiveTerminalSupervisorState &&
        other.status == status &&
        other.generation == generation &&
        other.failureKind == failureKind &&
        other.isForegroundOnly == isForegroundOnly;
  }

  @override
  int get hashCode =>
      Object.hash(status, generation, failureKind, isForegroundOnly);

  @override
  String toString() {
    return 'ActiveTerminalSupervisorState('
        '${status.name}, $generation, ${failureKind?.name ?? 'none'}, '
        'foregroundOnly: $isForegroundOnly)';
  }
}

/// Bounded automatic recovery limits. A manual retry gets a fresh generation
/// and window so an intentional user action is never consumed by stale work.
final class ActiveTerminalSupervisorRetryPolicy {
  const ActiveTerminalSupervisorRetryPolicy({
    this.maximumAutomaticAttempts = 2,
    this.maximumElapsed = const Duration(seconds: 20),
  }) : assert(maximumAutomaticAttempts > 0);

  final int maximumAutomaticAttempts;
  final Duration maximumElapsed;
}

/// Owns the Live terminal lifecycle above the stream, secure resume document,
/// foreground service and recovery generation boundaries.
final class ActiveTerminalSupervisorController
    extends Notifier<ActiveTerminalSupervisorState> {
  ActiveLiveTerminalIntent? _intent;
  StreamSubscription<ActiveLiveTerminalStreamEvent>? _streamEvents;
  StreamSubscription<TerminalForegroundServiceEvent>? _serviceEvents;
  ActiveLiveTerminalStreamingPort? _stream;
  TerminalForegroundService? _service;
  TerminalResumeRepository? _resumes;
  Future<void>? _operation;
  Future<void>? _closingFuture;
  Future<TerminalForegroundServiceCommandResult>? _serviceStartFuture;
  Future<void>? _resumeSaveFuture;
  int _generation = 0;
  int _automaticAttempts = 0;
  DateTime? _automaticAttemptStartedAt;
  bool _serviceStarted = false;
  bool _serviceStartRequested = false;
  bool _foregroundOnlyWasClosed = false;
  bool _isBackground = false;
  bool _resourcesClosed = false;
  bool _disposed = false;
  bool _rootAccessAllowed = true;
  int _rootAccessGeneration = 0;

  /// The active intent stays controller-private in normal rendering; it is
  /// exposed only for routes that are already authorized and need ephemeral
  /// chrome driven from the intent.
  ActiveLiveTerminalIntent? get currentIntent => _intent;

  /// Invalidates queued opening and recovery work without disrupting an
  /// already-open background-capable terminal.
  void setRootAccessAllowed(bool allowed) {
    if (_rootAccessAllowed == allowed) {
      return;
    }

    _rootAccessAllowed = allowed;
    _rootAccessGeneration += 1;
    if (!allowed && _hasUnhealthyOperation()) {
      unawaited(_closeUnhealthyOperationForRootLock());
    }
  }

  @override
  ActiveTerminalSupervisorState build() {
    _disposed = false;
    final ActiveLiveTerminalStreamingPort stream = ref.read(
      activeTerminalStreamingPortProvider,
    );
    _stream = stream;
    _streamEvents = stream.events.listen(_handleStreamEvent);
    final TerminalForegroundService service = ref.read(
      activeTerminalForegroundServiceProvider,
    );
    _service = service;
    _serviceEvents = service.events.listen(_handleServiceEvent);
    final TerminalResumeRepository resumes = ref.read(
      activeTerminalResumeRepositoryProvider,
    );
    _resumes = resumes;
    ref.onDispose(() {
      _disposed = true;
      _generation += 1;
      unawaited(_streamEvents?.cancel());
      unawaited(_serviceEvents?.cancel());
      if (!_resourcesClosed && _closingFuture == null) {
        unawaited(_releaseResources());
      }
    });
    return const ActiveTerminalSupervisorState.idle();
  }

  Future<void> openLive(ActiveLiveTerminalIntent intent) async {
    final int rootAccessGeneration = _rootAccessGeneration;
    if (!_hasRootAccess(rootAccessGeneration)) {
      return;
    }
    final Future<void>? closing = _closingFuture;
    if (closing != null) {
      await closing;
    }
    if (!_hasRootAccess(rootAccessGeneration)) {
      return;
    }
    if (_intent == intent && _operation != null) {
      await _operation;
      return;
    }
    if (_intent != null) {
      await exit(ActiveTerminalSupervisorExitReason.profileReplacement);
    }
    if (!_hasRootAccess(rootAccessGeneration)) {
      return;
    }

    _intent = intent;
    _resourcesClosed = false;
    _isBackground = false;
    _foregroundOnlyWasClosed = false;
    _automaticAttempts = 0;
    _automaticAttemptStartedAt = null;
    final int generation = _nextGeneration();
    await _track(_openInitially(generation, rootAccessGeneration));
  }

  Future<void> handleLifecycle(AppLifecycleState lifecycle) async {
    if (_disposed || _intent == null) {
      return;
    }
    if (lifecycle == AppLifecycleState.detached) {
      await handleTaskRemoved();
      return;
    }
    if (_isBackgroundState(lifecycle)) {
      _isBackground = true;
      final bool keepAlive = _serviceStarted;
      _stream?.handleLifecycle(lifecycle, keepAlive: keepAlive);
      if (keepAlive &&
          state.status == ActiveTerminalSupervisorStatus.activeForeground) {
        _publish(ActiveTerminalSupervisorStatus.activeBackground);
      } else if (!keepAlive) {
        _foregroundOnlyWasClosed = true;
        _publish(ActiveTerminalSupervisorStatus.idle);
      }
      return;
    }
    if (lifecycle != AppLifecycleState.resumed) {
      return;
    }

    _isBackground = false;
    if (_foregroundOnlyWasClosed) {
      final int rootAccessGeneration = _rootAccessGeneration;
      if (!_hasRootAccess(rootAccessGeneration)) {
        return;
      }
      _foregroundOnlyWasClosed = false;
      final int generation = _nextGeneration();
      await _track(
        _openAfterForegroundOnlyBackground(generation, rootAccessGeneration),
      );
      return;
    }
    if (state.status == ActiveTerminalSupervisorStatus.activeBackground) {
      _publish(ActiveTerminalSupervisorStatus.activeForeground);
    }
  }

  Future<void> retry() async {
    final int rootAccessGeneration = _rootAccessGeneration;
    if (!_hasRootAccess(rootAccessGeneration) ||
        _intent == null ||
        _closingFuture != null) {
      return;
    }
    final Future<void>? pending = _operation;
    if (pending != null) {
      await pending;
      return;
    }
    if (!_hasRootAccess(rootAccessGeneration)) {
      return;
    }
    _automaticAttempts = 0;
    _automaticAttemptStartedAt = null;
    final int generation = _nextGeneration();
    await _track(_recover(generation, rootAccessGeneration, automatic: false));
  }

  Future<void> exit(ActiveTerminalSupervisorExitReason reason) {
    return _exitInternal();
  }

  Future<void> handleTaskRemoved() {
    return _exitInternal();
  }

  Future<void> _openInitially(int generation, int rootAccessGeneration) async {
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    _publish(ActiveTerminalSupervisorStatus.opening, generation: generation);
    final TerminalForegroundService? service = _service;
    if (service == null) {
      return;
    }
    TerminalForegroundServicePermissionStatus permission =
        TerminalForegroundServicePermissionStatus.unavailable;
    try {
      permission = await service.permissionStatus();
    } on Object {
      permission = TerminalForegroundServicePermissionStatus.unavailable;
    }
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    if (permission == TerminalForegroundServicePermissionStatus.granted) {
      _serviceStartRequested = true;
      final bool serviceStarted = await _startForegroundService(service);
      if (!_canContinue(generation, rootAccessGeneration)) {
        return;
      }
      _serviceStartRequested = false;
      _serviceStarted = serviceStarted;
    } else {
      _serviceStarted = false;
    }
    await _saveResumeQuietly(generation, rootAccessGeneration);
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    await _openOrRecover(generation, rootAccessGeneration, automatic: false);
  }

  Future<void> _openAfterForegroundOnlyBackground(
    int generation,
    int rootAccessGeneration,
  ) async {
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    _publish(ActiveTerminalSupervisorStatus.opening, generation: generation);
    await _openOrRecover(generation, rootAccessGeneration, automatic: false);
  }

  Future<void> _openOrRecover(
    int generation,
    int rootAccessGeneration, {
    required bool automatic,
  }) async {
    final ActiveLiveTerminalStreamOpenResult opened = await _openPty(
      generation,
      rootAccessGeneration,
    );
    if (!_canContinue(generation, rootAccessGeneration) ||
        opened == ActiveLiveTerminalStreamOpenResult.opened) {
      return;
    }
    await _recover(
      generation,
      rootAccessGeneration,
      automatic: automatic,
      ptyAlreadyTried: true,
    );
  }

  Future<ActiveLiveTerminalStreamOpenResult> _openPty(
    int generation,
    int rootAccessGeneration,
  ) async {
    final ActiveLiveTerminalIntent? intent = _intent;
    final ActiveLiveTerminalStreamingPort? stream = _stream;
    if (intent == null ||
        stream == null ||
        !_canContinue(generation, rootAccessGeneration)) {
      return ActiveLiveTerminalStreamOpenResult.unavailable;
    }
    final ActiveLiveTerminalStreamOpenResult result = await stream.open(intent);
    if (!_canContinue(generation, rootAccessGeneration)) {
      return ActiveLiveTerminalStreamOpenResult.unavailable;
    }
    if (result == ActiveLiveTerminalStreamOpenResult.opened) {
      _publish(
        _isBackground
            ? ActiveTerminalSupervisorStatus.activeBackground
            : ActiveTerminalSupervisorStatus.activeForeground,
        generation: generation,
      );
    }
    return result;
  }

  Future<void> _recover(
    int generation,
    int rootAccessGeneration, {
    required bool automatic,
    bool ptyAlreadyTried = false,
  }) async {
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    if (automatic &&
        !_claimAutomaticAttempt(generation, rootAccessGeneration)) {
      return;
    }
    _publish(ActiveTerminalSupervisorStatus.recovering, generation: generation);

    if (!ptyAlreadyTried) {
      final ActiveLiveTerminalStreamOpenResult ptyResult = await _openPty(
        generation,
        rootAccessGeneration,
      );
      if (!_canContinue(generation, rootAccessGeneration) ||
          ptyResult == ActiveLiveTerminalStreamOpenResult.opened) {
        return;
      }
      _publish(
        ActiveTerminalSupervisorStatus.recovering,
        generation: generation,
      );
    }

    final ActiveLiveTerminalIntent? intent = _intent;
    if (intent == null || !_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    final ActiveLiveTerminalConnectionRecoveryResult connection = await ref
        .read(activeTerminalConnectionPortProvider)
        .recover(intent.profileReference);
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    if (connection != ActiveLiveTerminalConnectionRecoveryResult.recovered) {
      _awaitRetryForConnection(connection, generation, rootAccessGeneration);
      return;
    }

    final ActiveLiveTerminalStreamOpenResult reattached = await _openPty(
      generation,
      rootAccessGeneration,
    );
    if (!_canContinue(generation, rootAccessGeneration) ||
        reattached == ActiveLiveTerminalStreamOpenResult.opened) {
      return;
    }
    _awaitRetry(
      ActiveTerminalSupervisorFailureKind.streamUnavailable,
      generation,
      rootAccessGeneration,
    );
  }

  bool _claimAutomaticAttempt(int generation, int rootAccessGeneration) {
    if (!_canContinue(generation, rootAccessGeneration)) {
      return false;
    }
    final DateTime now = ref.read(activeTerminalSupervisorClockProvider)();
    final DateTime? startedAt = _automaticAttemptStartedAt;
    if (startedAt == null) {
      _automaticAttemptStartedAt = now;
    }
    final ActiveTerminalSupervisorRetryPolicy retryPolicy = ref.read(
      activeTerminalSupervisorRetryPolicyProvider,
    );
    final bool elapsed =
        startedAt != null &&
        now.difference(startedAt) > retryPolicy.maximumElapsed;
    if (elapsed || _automaticAttempts >= retryPolicy.maximumAutomaticAttempts) {
      _awaitRetry(
        ActiveTerminalSupervisorFailureKind.retryExhausted,
        generation,
        rootAccessGeneration,
      );
      return false;
    }
    _automaticAttempts += 1;
    return true;
  }

  void _awaitRetryForConnection(
    ActiveLiveTerminalConnectionRecoveryResult result,
    int generation,
    int rootAccessGeneration,
  ) {
    final ActiveTerminalSupervisorFailureKind failure = switch (result) {
      ActiveLiveTerminalConnectionRecoveryResult.hostKeyApproval =>
        ActiveTerminalSupervisorFailureKind.hostKeyApproval,
      ActiveLiveTerminalConnectionRecoveryResult.profileMissing ||
      ActiveLiveTerminalConnectionRecoveryResult.targetRejected =>
        ActiveTerminalSupervisorFailureKind.targetUnavailable,
      ActiveLiveTerminalConnectionRecoveryResult.authenticationFailed =>
        ActiveTerminalSupervisorFailureKind.authenticationFailed,
      ActiveLiveTerminalConnectionRecoveryResult.recovered ||
      ActiveLiveTerminalConnectionRecoveryResult.failed ||
      ActiveLiveTerminalConnectionRecoveryResult.superseded =>
        ActiveTerminalSupervisorFailureKind.connectionUnavailable,
    };
    _awaitRetry(failure, generation, rootAccessGeneration);
  }

  void _awaitRetry(
    ActiveTerminalSupervisorFailureKind failure,
    int generation,
    int rootAccessGeneration,
  ) {
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    _publish(
      ActiveTerminalSupervisorStatus.awaitingRetry,
      generation: generation,
      failureKind: failure,
    );
  }

  Future<void> _exitInternal() {
    final Future<void>? existing = _closingFuture;
    if (existing != null) {
      return existing;
    }
    if (_intent == null &&
        state.status == ActiveTerminalSupervisorStatus.idle) {
      return Future<void>.value();
    }
    final int generation = _nextGeneration();
    _intent = null;
    _foregroundOnlyWasClosed = false;
    _isBackground = false;
    _publish(ActiveTerminalSupervisorStatus.closing, generation: generation);
    late final Future<void> closing;
    closing = _clearThenClose(generation).whenComplete(() {
      if (identical(_closingFuture, closing) && !_disposed) {
        _closingFuture = null;
        _serviceStarted = false;
        _publish(ActiveTerminalSupervisorStatus.idle, generation: generation);
      }
    });
    _closingFuture = closing;
    return closing;
  }

  Future<void> _closeUnhealthyOperationForRootLock() {
    final Future<void>? existing = _closingFuture;
    if (existing != null) {
      return existing;
    }
    if (_intent == null) {
      return Future<void>.value();
    }
    final int generation = _nextGeneration();
    _foregroundOnlyWasClosed = true;
    _publish(ActiveTerminalSupervisorStatus.closing, generation: generation);
    late final Future<void> closing;
    closing = _clearThenClose(generation).whenComplete(() {
      if (identical(_closingFuture, closing) && !_disposed) {
        _closingFuture = null;
        _serviceStarted = false;
        _publish(ActiveTerminalSupervisorStatus.idle, generation: generation);
      }
    });
    _closingFuture = closing;
    return closing;
  }

  Future<void> _clearThenClose(int generation) async {
    await _releaseResources();
    if (!_isCurrent(generation)) {
      return;
    }
  }

  Future<bool> _startForegroundService(
    TerminalForegroundService service,
  ) async {
    late final Future<TerminalForegroundServiceCommandResult> started;
    started = _invokeServiceStart(service).whenComplete(() {
      if (identical(_serviceStartFuture, started)) {
        _serviceStartFuture = null;
      }
    });
    _serviceStartFuture = started;
    return await started == TerminalForegroundServiceCommandResult.succeeded;
  }

  Future<TerminalForegroundServiceCommandResult> _invokeServiceStart(
    TerminalForegroundService service,
  ) async {
    try {
      return await service.start();
    } on Object {
      return TerminalForegroundServiceCommandResult.unavailable;
    }
  }

  Future<void> _saveResumeQuietly(
    int generation,
    int rootAccessGeneration,
  ) async {
    if (!_canContinue(generation, rootAccessGeneration)) {
      return;
    }
    final ActiveLiveTerminalIntent? intent = _intent;
    final TerminalResumeRepository? resumes = _resumes;
    if (intent == null || resumes == null) {
      return;
    }
    late final Future<void> saving;
    saving = Future<void>.sync(() => resumes.save(intent.toResumeDescriptor()))
        .whenComplete(() {
          if (identical(_resumeSaveFuture, saving)) {
            _resumeSaveFuture = null;
          }
        });
    _resumeSaveFuture = saving;
    try {
      await saving;
    } on Object {
      return;
    }
  }

  Future<void> _clearResumeQuietly() async {
    final Future<void>? pendingSave = _resumeSaveFuture;
    if (pendingSave != null) {
      try {
        await pendingSave;
      } on Object {
        // A failed save cannot leave a new document to clear.
      }
    }
    final TerminalResumeRepository? resumes = _resumes;
    if (resumes == null) {
      return;
    }
    try {
      await resumes.clear();
    } on Object {
      return;
    }
  }

  Future<void> _releaseResources() async {
    if (_resourcesClosed) {
      return;
    }
    await _clearResumeQuietly();
    final Future<TerminalForegroundServiceCommandResult>? pendingStart =
        _serviceStartFuture;
    if (pendingStart != null) {
      await pendingStart;
    }
    final TerminalForegroundService? service = _service;
    if (service != null && (_serviceStarted || _serviceStartRequested)) {
      try {
        await service.stop();
      } on Object {
        // Best-effort platform cleanup cannot retain the Live stream.
      }
    }
    _serviceStarted = false;
    _serviceStartRequested = false;
    final ActiveLiveTerminalStreamingPort? stream = _stream;
    if (stream != null) {
      try {
        await stream.close();
      } on Object {
        // Explicit exits must complete even when the remote PTY is already gone.
      }
    }
    _resourcesClosed = true;
  }

  void _handleStreamEvent(ActiveLiveTerminalStreamEvent event) {
    final int rootAccessGeneration = _rootAccessGeneration;
    if (_disposed ||
        !_hasRootAccess(rootAccessGeneration) ||
        _intent == null ||
        _closingFuture != null ||
        _operation != null ||
        event.interruption !=
            ActiveLiveTerminalStreamInterruption.recoverable) {
      return;
    }
    final int generation = _generation;
    unawaited(
      _track(_recover(generation, rootAccessGeneration, automatic: true)),
    );
  }

  void _handleServiceEvent(TerminalForegroundServiceEvent event) {
    if (event == TerminalForegroundServiceEvent.taskRemoved) {
      unawaited(handleTaskRemoved());
    }
  }

  Future<void> _track(Future<void> operation) {
    late final Future<void> tracked;
    tracked = operation.whenComplete(() {
      if (identical(_operation, tracked)) {
        _operation = null;
      }
    });
    _operation = tracked;
    return tracked;
  }

  int _nextGeneration() {
    _generation += 1;
    return _generation;
  }

  bool _isCurrent(int generation) {
    return !_disposed && _closingFuture == null && generation == _generation;
  }

  bool _hasRootAccess(int rootAccessGeneration) {
    return !_disposed &&
        _rootAccessAllowed &&
        rootAccessGeneration == _rootAccessGeneration;
  }

  bool _canContinue(int generation, int rootAccessGeneration) {
    return _isCurrent(generation) && _hasRootAccess(rootAccessGeneration);
  }

  bool _hasUnhealthyOperation() {
    if (_serviceStartRequested || _serviceStartFuture != null) {
      return true;
    }
    return switch (state.status) {
      ActiveTerminalSupervisorStatus.opening ||
      ActiveTerminalSupervisorStatus.recovering ||
      ActiveTerminalSupervisorStatus.awaitingRetry => true,
      ActiveTerminalSupervisorStatus.idle => _operation != null,
      ActiveTerminalSupervisorStatus.activeForeground ||
      ActiveTerminalSupervisorStatus.activeBackground ||
      ActiveTerminalSupervisorStatus.closing => false,
    };
  }

  bool _isBackgroundState(AppLifecycleState lifecycle) {
    return lifecycle == AppLifecycleState.hidden ||
        lifecycle == AppLifecycleState.paused;
  }

  void _publish(
    ActiveTerminalSupervisorStatus status, {
    int? generation,
    ActiveTerminalSupervisorFailureKind? failureKind,
  }) {
    if (_disposed) {
      return;
    }
    state = ActiveTerminalSupervisorState(
      status: status,
      generation: generation ?? _generation,
      failureKind: failureKind,
      isForegroundOnly: _intent != null && !_serviceStarted,
    );
  }
}

final class _ConnectionProfilesLiveTerminalProfileResolver
    implements ActiveLiveTerminalProfileResolver {
  const _ConnectionProfilesLiveTerminalProfileResolver(this._ref);

  final Ref _ref;

  @override
  Future<ConnectionProfile?> resolve(String profileReference) async {
    final List<ConnectionProfile> profiles = await _ref.read(
      connectionProfilesProvider.future,
    );
    for (final ConnectionProfile profile in profiles) {
      if (profile.id == profileReference) {
        return profile;
      }
    }
    return null;
  }
}

final class _RiverpodActiveLiveTerminalConnectionPort
    implements ActiveLiveTerminalConnectionPort {
  const _RiverpodActiveLiveTerminalConnectionPort({
    required this.ref,
    required this.profiles,
  });

  final Ref ref;
  final ActiveLiveTerminalProfileResolver profiles;

  @override
  Future<ActiveLiveTerminalConnectionRecoveryResult> recover(
    String profileReference,
  ) async {
    final ConnectionProfile? profile = await profiles.resolve(profileReference);
    if (profile == null) {
      return ActiveLiveTerminalConnectionRecoveryResult.profileMissing;
    }
    final ActiveConnectionRecoveryOutcome outcome = await ref
        .read(activeConnectionProvider.notifier)
        .recoverProfile(profile);
    return switch (outcome) {
      ActiveConnectionRecoveryOutcome.connected =>
        ActiveLiveTerminalConnectionRecoveryResult.recovered,
      ActiveConnectionRecoveryOutcome.hostKeyApprovalRequired =>
        ActiveLiveTerminalConnectionRecoveryResult.hostKeyApproval,
      ActiveConnectionRecoveryOutcome.targetRejected =>
        ActiveLiveTerminalConnectionRecoveryResult.targetRejected,
      ActiveConnectionRecoveryOutcome.authenticationFailed =>
        ActiveLiveTerminalConnectionRecoveryResult.authenticationFailed,
      ActiveConnectionRecoveryOutcome.superseded =>
        ActiveLiveTerminalConnectionRecoveryResult.superseded,
      ActiveConnectionRecoveryOutcome.failed =>
        ActiveLiveTerminalConnectionRecoveryResult.failed,
    };
  }
}

final class _RiverpodActiveLiveTerminalStreamingPort
    implements ActiveLiveTerminalStreamingPort {
  _RiverpodActiveLiveTerminalStreamingPort(this._ref) {
    _ref.listen<StreamingTerminalState>(
      streamingTerminalProvider,
      _handleStreamingState,
    );
    _ref.onDispose(() {
      unawaited(_events.close());
    });
  }

  final Ref _ref;
  final StreamController<ActiveLiveTerminalStreamEvent> _events =
      StreamController<ActiveLiveTerminalStreamEvent>.broadcast();

  @override
  Stream<ActiveLiveTerminalStreamEvent> get events => _events.stream;

  @override
  Future<void> close() async {
    await _ref.read(streamingTerminalProvider.notifier).closeExplicitly();
  }

  @override
  void handleLifecycle(AppLifecycleState state, {required bool keepAlive}) {
    _ref
        .read(streamingTerminalProvider.notifier)
        .handleLifecycle(state, keepPaneLiveAlive: keepAlive);
  }

  @override
  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  ) async {
    final ActiveConnectionState connection = _ref.read(
      activeConnectionProvider,
    );
    final SshInteractiveClient? client = connection.interactiveClient;
    if (!connection.hasUsableSession ||
        connection.selectedProfileId != intent.profileReference ||
        client == null) {
      return ActiveLiveTerminalStreamOpenResult.unavailable;
    }
    final ActiveLiveTerminalGrid? grid = intent.grid;
    final StreamingTerminalOpenOutcome outcome = await _ref
        .read(streamingTerminalProvider.notifier)
        .openCommand(
          client,
          TmuxCommands.attachPane(
            sessionId: intent.sessionId,
            paneId: intent.paneId,
            focus: intent.focus,
            fitToViewport: intent.fitToViewport,
          ),
          pty: grid == null
              ? const SshPtyConfig()
              : SshPtyConfig(cols: grid.columns, rows: grid.rows),
        );
    return switch (outcome.kind) {
      StreamingTerminalOpenOutcomeKind.opened =>
        ActiveLiveTerminalStreamOpenResult.opened,
      StreamingTerminalOpenOutcomeKind.interrupted =>
        ActiveLiveTerminalStreamOpenResult.unavailable,
      StreamingTerminalOpenOutcomeKind.failed =>
        ActiveLiveTerminalStreamOpenResult.failed,
    };
  }

  void _handleStreamingState(
    StreamingTerminalState? previous,
    StreamingTerminalState next,
  ) {
    final StreamingTerminalInterruption? interruption = next.interruption;
    if (next.sessionMode != StreamingTerminalSessionMode.paneLive ||
        interruption == null) {
      return;
    }
    final ActiveLiveTerminalStreamInterruption category =
        interruption.isRecoverable
        ? ActiveLiveTerminalStreamInterruption.recoverable
        : ActiveLiveTerminalStreamInterruption.terminal;
    _events.add(ActiveLiveTerminalStreamEvent.interrupted(category));
  }
}
