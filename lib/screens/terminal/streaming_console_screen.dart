import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/models/active_live_terminal_intent.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/active_terminal_supervisor_provider.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/streaming_terminal_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/pane_console_launcher.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/terminal/streaming_input_encoder.dart';
import 'package:telemux/services/platform/terminal_foreground_service.dart';
import 'package:telemux/services/tmux/tmux_live_history_controller.dart';
import 'package:telemux/widgets/terminal/background_continuity_prompt.dart';
import 'package:telemux/widgets/terminal/keep_screen_on_scope.dart';
import 'package:telemux/widgets/terminal/live_reconnect_banner.dart';
import 'package:telemux/widgets/terminal/quick_command_editor_sheet.dart';
import 'package:telemux/widgets/terminal/streaming_terminal_view.dart';
import 'package:telemux/widgets/terminal/terminal_compose_sheet.dart';
import 'package:telemux/widgets/terminal/terminal_console_keys_bar.dart';
import 'package:telemux/widgets/terminal/terminal_floating_control.dart';
import 'package:telemux/widgets/terminal/terminal_jump_to_bottom_button.dart';
import 'package:xterm/xterm.dart' show Terminal, TerminalController;

/// How the streaming console opens its PTY: a plain login shell, or `tmux
/// attach` to the originating pane's session so the stream mirrors that pane.
enum StreamingConsoleOpenMode { plainShell, tmuxAttach }

/// Live streaming console: it renders the xterm engine owned by
/// [streamingTerminalProvider], reflects the session lifecycle, re-opens the
/// shell on resume, and mounts the input chrome (keys bar, compose sheet, quick
/// commands, jump-to-bottom). Every chrome sink routes through a
/// [StreamingInputEncoder] that writes into the xterm engine, so input reaches
/// the remote pty via `terminal.onOutput` -> the session's stdin — no tmux
/// send-keys and no exec channel.
class StreamingConsoleScreen extends ConsumerStatefulWidget {
  const StreamingConsoleScreen({
    required this.title,
    required this.openMode,
    this.paneTarget,
    super.key,
  });

  final String title;
  final StreamingConsoleOpenMode openMode;

  // The pane this stream was opened for, when reached from the workspace pane
  // button. Used for the return-from-settings switch back to the classic
  // engine; null when the stream has no originating pane.
  final PaneConsoleLaunchTarget? paneTarget;

  @override
  ConsumerState<StreamingConsoleScreen> createState() =>
      _StreamingConsoleScreenState();
}

class _StreamingConsoleScreenState extends ConsumerState<StreamingConsoleScreen>
    with WidgetsBindingObserver {
  late final TerminalController _terminalController;
  late final ScrollController _scrollController;
  // Captured while the widget is still mounted so `dispose()` can tear the
  // session down without touching `ref` after unmount (unsafe in Riverpod 3.x).
  // The controller is a stable, kept-alive notifier instance.
  late final StreamingTerminalController _streamingController;
  ActiveTerminalSupervisorController? _liveSupervisor;
  // Local "live keyboard" toggle. When on, the keys bar mounts its inline
  // DirectInputField so the soft keyboard feeds keystrokes straight to the
  // encoder; when off, input comes from the keys-bar buttons and compose sheet.
  bool _liveKeyboard = false;
  bool _openShellScheduled = false;
  SshInteractiveClient? _scheduledOpenClient;
  _ViewportMeasurement? _latestViewportMeasurement;
  int _liveRouteGeneration = 0;
  TmuxLiveHistoryController? _liveHistoryController;
  StreamSubscription<TmuxLiveHistoryFailureKind>? _liveHistoryFailures;
  StreamSubscription<bool>? _liveHistoryAwayFromTailChanges;
  Object? _liveHistoryClient;
  bool _liveHistoryFailureShown = false;
  bool _liveHistoryAwayFromTail = false;
  bool _disposing = false;
  bool _settingsOverlayOpen = false;
  bool _closing = false;
  bool _allowRoutePop = false;
  bool _liveOpenRequested = false;
  bool _backgroundPromptVisible = false;
  bool _backgroundPermissionRequestPending = false;
  bool _backgroundRequirementHandled = false;
  bool _retryPending = false;
  bool _rootGateOpen = false;
  final _RootUnlockWork _rootUnlockWork = _RootUnlockWork();
  int _liveCapabilityGeneration = 0;

  @override
  void initState() {
    super.initState();
    _terminalController = TerminalController();
    _scrollController = ScrollController();
    _streamingController = ref.read(streamingTerminalProvider.notifier);
    if (_hasValidPaneLiveTarget) {
      _liveSupervisor = ref.read(activeTerminalSupervisorProvider.notifier);
    }
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual<AppLockState>(
      appLockProvider,
      _handleRootLockChanged,
      fireImmediately: true,
    );
    if (_hasValidPaneLiveTarget) {
      ref.listenManual<ActiveTerminalSupervisorState>(
        activeTerminalSupervisorProvider,
        _handleLiveSupervisorChanged,
        fireImmediately: true,
      );
      ref.listenManual<ActiveConnectionState>(
        activeConnectionProvider,
        _handleLiveConnectionChanged,
        fireImmediately: true,
      );
    } else if (!_isPaneLive) {
      ref.listenManual<SshInteractiveClient?>(
        activeInteractiveClientProvider,
        _handleInteractiveClientChanged,
        fireImmediately: true,
      );
    }
    ref.listenManual<AsyncValue<TerminalSettings>>(
      terminalSettingsProvider,
      _handleTerminalSettingsChanged,
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _disposing = true;
    WidgetsBinding.instance.removeObserver(this);
    _streamingController.setRootAccessAllowed(false);
    _invalidateLiveRoute();
    _terminalController.dispose();
    _scrollController.dispose();
    if (!_isPaneLive) {
      // Tear the shell session down. The controller synchronously detaches its
      // engine, while pane Live cleanup remains owned by the supervisor.
      unawaited(_streamingController.disposeSession());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (_isPaneLive) {
      if (_settingsOverlayOpen && state == AppLifecycleState.resumed) {
        return;
      }
      if (state == AppLifecycleState.resumed &&
          _deferForRootUnlock(_RootUnlockAction.resumeLifecycle)) {
        return;
      }
      unawaited(_liveSupervisor?.handleLifecycle(state));
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _invalidateLiveRoute();
    }
    ref.read(streamingTerminalProvider.notifier).handleAppLifecycle(state);
    // Backgrounding closed the session, so returning to the foreground reopens
    // it per the mode: a fresh shell for `plainShell`, or a re-attach to the
    // persistent session for `tmuxAttach`.
    if (state == AppLifecycleState.resumed) {
      if (_deferForRootUnlock(_RootUnlockAction.resumeLifecycle)) {
        return;
      }
      _reopenAfterResume();
    }
  }

  void _handleRootLockChanged(AppLockState? _, AppLockState next) {
    if (_rootGateOpen != next.isUnlocked) {
      _liveCapabilityGeneration += 1;
    }
    if (!next.isUnlocked) {
      _rootGateOpen = false;
      _streamingController.setRootAccessAllowed(false);
      _liveSupervisor?.setRootAccessAllowed(false);
      return;
    }
    _rootGateOpen = true;
    _streamingController.setRootAccessAllowed(true);
    _liveSupervisor?.setRootAccessAllowed(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _rootGateOpen) {
        _runDeferredRootUnlockWork();
      }
    });
  }

  bool _deferForRootUnlock(_RootUnlockAction action) {
    if (_rootGateOpen) {
      return false;
    }
    _rootUnlockWork.defer(action);
    return true;
  }

  void _runDeferredRootUnlockWork() {
    if (!mounted ||
        !_rootGateOpen ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }

    final _RootUnlockWorkSnapshot work = _rootUnlockWork.take();
    if (work.applyViewport) {
      _applyLatestViewportMeasurement();
    }
    if (work.resumeLifecycle) {
      _releaseDeferredResume();
    }
    if (work.openTerminal) {
      _releaseDeferredTerminalOpen();
    }
  }

  void _releaseDeferredResume() {
    if (!mounted ||
        !_rootGateOpen ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }
    if (_isPaneLive) {
      if (_deferForRootUnlock(_RootUnlockAction.resumeLifecycle)) {
        return;
      }
      unawaited(_liveSupervisor?.handleLifecycle(AppLifecycleState.resumed));
      return;
    }
    _reopenAfterResume();
  }

  void _releaseDeferredTerminalOpen() {
    if (!mounted ||
        !_rootGateOpen ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }
    if (_isPaneLive) {
      _requestPaneLiveOpen();
      return;
    }
    final SshInteractiveClient? client = ref.read(
      activeInteractiveClientProvider,
    );
    if (client != null) {
      _scheduleOpenShell(client);
    }
  }

  // Opens the interactive shell when a connected client is available. A null
  // client leaves the console idle until the provider listener sees one.
  void _handleInteractiveClientChanged(
    SshInteractiveClient? previous,
    SshInteractiveClient? next,
  ) {
    if (next == null) {
      _scheduledOpenClient = null;
      return;
    }
    if (identical(previous, next)) {
      return;
    }

    _scheduleOpenShell(next);
  }

  void _handleLiveConnectionChanged(
    ActiveConnectionState? previous,
    ActiveConnectionState next,
  ) {
    _replaceLiveHistoryForConnection(next);
  }

  void _handleLiveSupervisorChanged(
    ActiveTerminalSupervisorState? previous,
    ActiveTerminalSupervisorState next,
  ) {
    if (!_hasValidPaneLiveTarget || previous?.generation == next.generation) {
      return;
    }
    _replaceLiveHistoryForConnection(ref.read(activeConnectionProvider));
  }

  // A new stream generation can retain the same authenticated SSH client. In
  // that case, preserving the controller also preserves its owned copy-mode.
  void _replaceLiveHistoryForConnection(ActiveConnectionState connection) {
    if (!_hasValidPaneLiveTarget) {
      return;
    }
    final PaneConsoleLaunchTarget? target = widget.paneTarget;
    final Object? client = connection.execClient;
    if (target == null ||
        client == null ||
        connection.selectedProfileId != target.profileReference) {
      _retireLiveHistory();
      return;
    }
    if (identical(_liveHistoryClient, client)) {
      return;
    }

    _retireLiveHistory();
    final int routeGeneration = _liveRouteGeneration;
    final SshExecClient? execClient = connection.execClient;
    if (execClient == null) {
      return;
    }
    final TmuxLiveHistoryController history = TmuxLiveHistoryController(
      client: execClient,
      sessionId: target.sessionId,
      paneId: target.paneId,
      routeGeneration: routeGeneration,
      currentRouteGeneration: () => _liveRouteGeneration,
    );
    _liveHistoryController = history;
    _liveHistoryClient = client;
    _liveHistoryFailureShown = false;
    _setLiveHistoryAwayFromTail(history.isAwayFromTail);
    _liveHistoryFailures = history.failures.listen((
      TmuxLiveHistoryFailureKind failure,
    ) {
      if (!mounted ||
          routeGeneration != _liveRouteGeneration ||
          _liveHistoryFailureShown) {
        return;
      }
      _liveHistoryFailureShown = true;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Terminal history is unavailable')),
      );
    });
    _liveHistoryAwayFromTailChanges = history.awayFromTailChanges.listen((
      bool isAwayFromTail,
    ) {
      if (!mounted || routeGeneration != _liveRouteGeneration) {
        return;
      }
      _setLiveHistoryAwayFromTail(isAwayFromTail);
    });
  }

  void _handleTerminalSettingsChanged(
    AsyncValue<TerminalSettings>? previous,
    AsyncValue<TerminalSettings> next,
  ) {
    if (!_isPaneLive || !_hasReadyTerminalSettings(next)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _requestPaneLiveOpen();
      }
    });
  }

  bool _hasReadyTerminalSettings(AsyncValue<TerminalSettings> settings) {
    return settings is AsyncData<TerminalSettings> &&
        !settings.isLoading &&
        !settings.hasError;
  }

  // Opening mutates a provider, so it is always scheduled after layout. This
  // also covers the pane-console replacement path where the connected client can
  // arrive one frame after the streaming route mounts.
  void _scheduleOpenShell(SshInteractiveClient client) {
    _scheduledOpenClient = client;
    if (_deferForRootUnlock(_RootUnlockAction.openTerminal) ||
        _openShellScheduled ||
        _closing ||
        _settingsOverlayOpen) {
      return;
    }

    _openShellScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openShellScheduled = false;
      final SshInteractiveClient? scheduledClient = _scheduledOpenClient;
      _scheduledOpenClient = null;
      if (!mounted ||
          scheduledClient == null ||
          _deferForRootUnlock(_RootUnlockAction.openTerminal) ||
          _closing ||
          _settingsOverlayOpen ||
          !_isCurrentConsoleRoute()) {
        return;
      }

      final SshInteractiveClient? currentClient = ref.read(
        activeInteractiveClientProvider,
      );
      if (!identical(currentClient, scheduledClient)) {
        return;
      }

      _openSession(scheduledClient);
    });
  }

  bool get _isPaneLive {
    return widget.openMode == StreamingConsoleOpenMode.tmuxAttach &&
        widget.paneTarget != null;
  }

  bool get _hasValidPaneLiveTarget {
    return widget.paneTarget?.hasValidLiveIntent ?? false;
  }

  // Opens only foreground-owned SSH shells. Pane Live opening is delegated to
  // the supervisor so lifecycle, recovery, resume and service ownership cannot
  // split across the route and provider layers.
  void _openSession(SshInteractiveClient client) {
    if (_deferForRootUnlock(_RootUnlockAction.openTerminal) ||
        !mounted ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }
    unawaited(_streamingController.openShell(client));
  }

  void _handleInitialViewportResize(Terminal terminal, int cols, int rows) {
    if (!mounted ||
        cols <= 0 ||
        rows <= 0 ||
        !identical(_streamingController.terminal, terminal)) {
      return;
    }

    final _ViewportMeasurement measurement = _ViewportMeasurement(
      terminal: terminal,
      cols: cols,
      rows: rows,
    );
    _latestViewportMeasurement = measurement;
    if (_deferForRootUnlock(_RootUnlockAction.applyViewport)) {
      if (_isPaneLive) {
        _deferForRootUnlock(_RootUnlockAction.openTerminal);
      }
      return;
    }
    _applyLatestViewportMeasurement();
    if (_isPaneLive) {
      _requestPaneLiveOpen();
    }
  }

  void _applyLatestViewportMeasurement() {
    final _ViewportMeasurement? measurement = _latestViewportMeasurement;
    if (!_rootGateOpen ||
        measurement == null ||
        !identical(_streamingController.terminal, measurement.terminal)) {
      return;
    }
    _streamingController.resizeViewport(measurement.cols, measurement.rows);
  }

  void _requestPaneLiveOpen() {
    if (_deferForRootUnlock(_RootUnlockAction.openTerminal) ||
        !_isPaneLive ||
        !_hasValidPaneLiveTarget ||
        _liveOpenRequested ||
        _backgroundPromptVisible ||
        _backgroundPermissionRequestPending ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }
    final PaneConsoleLaunchTarget? target = widget.paneTarget;
    final _ViewportMeasurement? measurement = _latestViewportMeasurement;
    final AsyncValue<TerminalSettings> settings = ref.read(
      terminalSettingsProvider,
    );
    if (target == null || !_hasReadyTerminalSettings(settings)) {
      return;
    }
    final TerminalSettings liveSettings =
        (settings as AsyncData<TerminalSettings>).value;
    ActiveLiveTerminalGrid? grid;
    if (liveSettings.livePaneFit) {
      final _ViewportMeasurement? measuredGrid = measurement;
      if (measuredGrid == null) {
        return;
      }
      grid = ActiveLiveTerminalGrid(
        columns: measuredGrid.cols,
        rows: measuredGrid.rows,
      );
    }
    final ActiveLiveTerminalIntent? intent = target.createLiveIntent(
      settings: liveSettings,
      grid: grid,
    );
    if (intent == null) {
      return;
    }
    if (_backgroundRequirementHandled) {
      _openPaneLive(intent);
      return;
    }
    unawaited(_openPaneLiveAfterPermissionCheck(intent));
  }

  Future<void> _openPaneLiveAfterPermissionCheck(
    ActiveLiveTerminalIntent intent,
  ) async {
    if (_liveOpenRequested ||
        _backgroundPromptVisible ||
        _backgroundPermissionRequestPending) {
      return;
    }
    TerminalForegroundServicePermissionStatus permission;
    try {
      permission = await ref
          .read(activeTerminalForegroundServiceProvider)
          .permissionStatus();
    } on Object {
      permission = TerminalForegroundServicePermissionStatus.unavailable;
    }
    if (!mounted || _closing || !_isCurrentConsoleRoute()) {
      return;
    }
    if (permission == TerminalForegroundServicePermissionStatus.denied) {
      setState(() {
        _backgroundPromptVisible = true;
      });
      return;
    }
    _openPaneLive(intent);
  }

  Future<void> _requestBackgroundPermission() async {
    if (_backgroundPermissionRequestPending) {
      return;
    }
    setState(() {
      _backgroundPermissionRequestPending = true;
    });
    try {
      await ref
          .read(activeTerminalForegroundServiceProvider)
          .requestNotificationPermission();
    } on Object {
      // The supervisor safely keeps this Live session foreground-only.
    }
    if (!mounted || _closing || !_isCurrentConsoleRoute()) {
      return;
    }
    setState(() {
      _backgroundPermissionRequestPending = false;
      _backgroundPromptVisible = false;
      _backgroundRequirementHandled = true;
    });
    _requestPaneLiveOpen();
  }

  void _continuePaneLiveForegroundOnly() {
    if (_backgroundPermissionRequestPending) {
      return;
    }
    setState(() {
      _backgroundPromptVisible = false;
      _backgroundRequirementHandled = true;
    });
    _requestPaneLiveOpen();
  }

  void _openPaneLive(ActiveLiveTerminalIntent intent) {
    if (_deferForRootUnlock(_RootUnlockAction.openTerminal) ||
        _liveOpenRequested ||
        _closing) {
      return;
    }
    _liveOpenRequested = true;
    final int capabilityGeneration = _liveCapabilityGeneration;
    unawaited(_openPaneLiveWithRootCapability(intent, capabilityGeneration));
  }

  Future<void> _openPaneLiveWithRootCapability(
    ActiveLiveTerminalIntent intent,
    int capabilityGeneration,
  ) async {
    await _liveSupervisor?.openLive(intent);
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
  }

  bool _hasCurrentRootCapability(int capabilityGeneration) {
    return mounted &&
        _rootGateOpen &&
        capabilityGeneration == _liveCapabilityGeneration;
  }

  void _invalidateLiveRoute({bool clearMeasurement = true}) {
    _liveRouteGeneration += 1;
    if (clearMeasurement) {
      _latestViewportMeasurement = null;
    }
    _clearLiveHistory();
  }

  void _retireLiveHistory() {
    _liveRouteGeneration += 1;
    _clearLiveHistory();
  }

  void _clearLiveHistory() {
    final StreamSubscription<TmuxLiveHistoryFailureKind>? failures =
        _liveHistoryFailures;
    _liveHistoryFailures = null;
    unawaited(failures?.cancel());
    final StreamSubscription<bool>? awayFromTailChanges =
        _liveHistoryAwayFromTailChanges;
    _liveHistoryAwayFromTailChanges = null;
    unawaited(awayFromTailChanges?.cancel());
    final TmuxLiveHistoryController? history = _liveHistoryController;
    _liveHistoryController = null;
    _liveHistoryClient = null;
    _liveHistoryFailureShown = false;
    _setLiveHistoryAwayFromTail(false);
    unawaited(history?.dispose());
  }

  void _setLiveHistoryAwayFromTail(bool isAwayFromTail) {
    if (_liveHistoryAwayFromTail == isAwayFromTail) {
      return;
    }
    if (!mounted || _disposing) {
      _liveHistoryAwayFromTail = isAwayFromTail;
      return;
    }
    setState(() {
      _liveHistoryAwayFromTail = isAwayFromTail;
    });
  }

  void _reopenAfterResume() {
    if (_isPaneLive) {
      return;
    }
    if (_deferForRootUnlock(_RootUnlockAction.resumeLifecycle) ||
        !mounted ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }
    final StreamingTerminalStatus status = ref
        .read(streamingTerminalProvider)
        .status;
    // Only re-open when backgrounding actually closed the session; a still-live
    // stream must not be torn down and replaced.
    if (status != StreamingTerminalStatus.closed) {
      return;
    }
    final SshInteractiveClient? client = ref.read(
      activeInteractiveClientProvider,
    );
    if (client == null) {
      return;
    }
    _scheduleOpenShell(client);
  }

  bool get _requiresNavigationClose {
    return widget.openMode == StreamingConsoleOpenMode.tmuxAttach &&
        widget.paneTarget != null;
  }

  bool _isCurrentSourceRoute(ModalRoute<Object?> sourceRoute) {
    return mounted &&
        _isCurrentConsoleRoute() &&
        identical(ModalRoute.of(context), sourceRoute);
  }

  bool _isCurrentConsoleRoute() {
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    return route?.isCurrent ?? true;
  }

  bool _beginClosing(ModalRoute<Object?> sourceRoute) {
    if (!_requiresNavigationClose ||
        _closing ||
        !_isCurrentSourceRoute(sourceRoute)) {
      return false;
    }

    setState(() {
      _closing = true;
    });
    _invalidateLiveRoute();
    return true;
  }

  Future<void> _closeThenPop() async {
    final ModalRoute<Object?>? sourceRoute = ModalRoute.of(context);
    if (sourceRoute == null || !_beginClosing(sourceRoute)) {
      return;
    }

    if (_hasValidPaneLiveTarget) {
      await _liveSupervisor?.exit(
        ActiveTerminalSupervisorExitReason.backToWorkspace,
      );
    } else {
      await _streamingController.closeForNavigation();
    }
    if (!mounted || !_isCurrentSourceRoute(sourceRoute)) {
      return;
    }

    setState(() {
      _allowRoutePop = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !sourceRoute.isCurrent || !_allowRoutePop) {
        return;
      }

      Navigator.of(context).pop();
    });
  }

  Future<void> _closeThenReplaceWithCapture(
    ModalRoute<Object?> sourceRoute,
    PaneConsoleLaunchTarget target,
  ) async {
    if (!_requiresNavigationClose) {
      if (!_isCurrentSourceRoute(sourceRoute)) {
        return;
      }

      unawaited(
        Navigator.of(context).pushReplacement<void, void>(
          paneConsoleRoute(TerminalEngine.classicCapture, target),
        ),
      );
      return;
    }
    if (!_beginClosing(sourceRoute)) {
      return;
    }

    if (_hasValidPaneLiveTarget) {
      await _liveSupervisor?.exit(
        ActiveTerminalSupervisorExitReason.switchToCapture,
      );
    } else {
      await _streamingController.closeForNavigation();
    }
    if (!mounted || !_isCurrentSourceRoute(sourceRoute)) {
      return;
    }

    setState(() {
      _allowRoutePop = true;
    });
    unawaited(
      Navigator.of(context).pushReplacement<void, void>(
        paneConsoleRoute(TerminalEngine.classicCapture, target),
      ),
    );
  }

  void _reopenAfterSettings() {
    if (_isPaneLive) {
      return;
    }
    if (_deferForRootUnlock(_RootUnlockAction.openTerminal) ||
        !mounted ||
        _closing ||
        _settingsOverlayOpen ||
        !_isCurrentConsoleRoute()) {
      return;
    }

    final StreamingTerminalStatus status = ref
        .read(streamingTerminalProvider)
        .status;
    if (status != StreamingTerminalStatus.idle &&
        status != StreamingTerminalStatus.closed) {
      return;
    }

    final SshInteractiveClient? client = ref.read(
      activeInteractiveClientProvider,
    );
    if (client != null) {
      _scheduleOpenShell(client);
    }
  }

  void _handlePopInvoked(bool didPop, Object? result) {
    if (didPop || !_requiresNavigationClose || _closing) {
      return;
    }

    unawaited(_closeThenPop());
  }

  @override
  Widget build(BuildContext context) {
    final bool appIsUnlocked = ref.watch(appLockProvider).isUnlocked;
    final StreamingTerminalState streamState = ref.watch(
      streamingTerminalProvider,
    );
    final ActiveTerminalSupervisorState? supervisorState =
        _hasValidPaneLiveTarget
        ? ref.watch(activeTerminalSupervisorProvider)
        : null;
    final bool hasClient =
        _hasValidPaneLiveTarget ||
        ref.watch(activeInteractiveClientProvider) != null;
    final AsyncValue<TerminalSettings> settings = ref.watch(
      terminalSettingsProvider,
    );
    final double fontScale = settings.value?.fontSize.scale ?? 1.0;
    // Never break rendering while the quick commands load/error: fall back to
    // four empty slots so the bar always has a full 1..4 slot list.
    final List<QuickCommand> quickCommands =
        ref.watch(quickCommandsProvider).value ??
        List<QuickCommand>.generate(4, (int i) => QuickCommand.empty(i + 1));
    final bool keepScreenOn =
        settings.value?.keepScreenOn ?? TerminalSettings.defaultKeepScreenOn;

    return KeepScreenOnScope(
      enabled: keepScreenOn,
      child: PopScope<Object?>(
      canPop: !_requiresNavigationClose || _allowRoutePop,
      onPopInvokedWithResult: _handlePopInvoked,
      child: Scaffold(
        body: SafeArea(
          // The controls float over the terminal (inside SafeArea, must-fix
          // F16) instead of sitting on a solid Material top bar, so the terminal
          // fills the full height behind the discs and every body state (live,
          // "Not connected", "Terminal unavailable") keeps its back + settings
          // affordances the removed AppBar used to provide.
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: _buildBody(
                  streamState,
                  supervisorState,
                  hasClient,
                  fontScale,
                  quickCommands,
                  appIsUnlocked,
                ),
              ),
              _buildFloatingTopControls(),
            ],
          ),
        ),
      ),
      ),
    );
  }

  // Floating top-left back + top-right settings discs that replace the removed
  // Material AppBar. Back routes through maybePop so the PopScope ->
  // _closeThenPop teardown of the Live session + foreground service still runs
  // (must-fix F15); it is disabled while closing, like settings.
  Widget _buildFloatingTopControls() {
    return Positioned(
      top: 8,
      left: 8,
      right: 8,
      child: Row(
        children: <Widget>[
          TerminalFloatingControl(
            child: terminalFloatingIconButton(
              key: const ValueKey<String>('console-back-button'),
              icon: Icons.arrow_back,
              tooltip: 'Back',
              onPressed: _closing
                  ? null
                  : () {
                      unawaited(Navigator.of(context).maybePop());
                    },
            ),
          ),
          const Spacer(),
          TerminalFloatingControl(
            child: terminalFloatingIconButton(
              key: const ValueKey<String>('console-settings-button'),
              icon: Icons.settings_outlined,
              tooltip: 'Terminal settings',
              onPressed: _closing || _settingsOverlayOpen
                  ? null
                  : () => unawaited(_openTerminalSettings()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    StreamingTerminalState streamState,
    ActiveTerminalSupervisorState? supervisorState,
    bool hasClient,
    double fontScale,
    List<QuickCommand> quickCommands,
    bool appIsUnlocked,
  ) {
    final int inputCapabilityGeneration = _liveCapabilityGeneration;
    // Nothing to attach to yet: show a plain message instead of an empty
    // terminal surface.
    if (_isPaneLive && !_hasValidPaneLiveTarget) {
      return const _StreamingConsoleMessage(
        icon: Icons.link_off,
        message: 'Terminal unavailable',
      );
    }
    if (!_isPaneLive &&
        !hasClient &&
        streamState.status == StreamingTerminalStatus.idle) {
      return const _StreamingConsoleMessage(
        icon: Icons.link_off,
        message: 'Not connected',
      );
    }

    // Input is only meaningful while the stream is live; a closed/failed session
    // has no stdin to reach, so the bar greys out (its buttons no-op).
    final bool liveIsActive =
        supervisorState?.status ==
            ActiveTerminalSupervisorStatus.activeForeground ||
        supervisorState?.status ==
            ActiveTerminalSupervisorStatus.activeBackground;
    final bool canInput =
        !_closing &&
        appIsUnlocked &&
        _rootGateOpen &&
        streamState.status == StreamingTerminalStatus.streaming &&
        (!_isPaneLive || liveIsActive);
    final Terminal terminal = _streamingController.terminal;
    final _StreamingStatusBanner? statusBanner = _isPaneLive
        ? null
        : _statusBanner(streamState);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (statusBanner case final _StreamingStatusBanner banner)
                      banner,
                    if (_isPaneLive &&
                        (supervisorState?.status ==
                                ActiveTerminalSupervisorStatus.awaitingRetry ||
                            _retryPending))
                      LiveReconnectBanner(
                        isPending: _retryPending,
                        onReconnect: () =>
                            unawaited(_retryLive(inputCapabilityGeneration)),
                        onBackToWorkspace: () {
                          unawaited(_closeThenPop());
                        },
                      ),
                    Expanded(
                      child: StreamingTerminalView(
                        terminal: terminal,
                        controller: _terminalController,
                        scrollController: _scrollController,
                        fontScale: fontScale,
                        onInitialViewportResize: (int cols, int rows) {
                          _handleInitialViewportResize(terminal, cols, rows);
                        },
                        onAlternateBufferScroll: _isPaneLive
                            ? (double deltaPixels) {
                                _handleLiveAlternateBufferScroll(
                                  deltaPixels,
                                  fontScale,
                                  inputCapabilityGeneration,
                                );
                              }
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.openMode == StreamingConsoleOpenMode.plainShell)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: TerminalJumpToBottomButton(onPressed: _jumpToBottom),
                ),
              if (_isPaneLive && _liveHistoryAwayFromTail)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: TerminalJumpToBottomButton(
                    onPressed: () =>
                        _jumpLiveHistoryToBottom(inputCapabilityGeneration),
                  ),
                ),
              if (_backgroundPromptVisible)
                Positioned.fill(
                  child: BackgroundContinuityPrompt(
                    isRequesting: _backgroundPermissionRequestPending,
                    onEnableNotifications: () {
                      unawaited(_requestBackgroundPermission());
                    },
                    onContinueWithoutBackground:
                        _continuePaneLiveForegroundOnly,
                  ),
                ),
            ],
          ),
        ),
        // The keys bar is the bottom-most child so the default Scaffold keyboard
        // resize shrinks the terminal and lets the bar (and its live field) ride
        // above the soft keyboard.
        TerminalConsoleKeysBar(
          onKeyPressed: (String text) {
            _sendLiteral(text, inputCapabilityGeneration);
          },
          onSpecialKeyPressed: (String tmuxKeyName) {
            _sendSpecialKey(tmuxKeyName, inputCapabilityGeneration);
          },
          onInputTap: () => _openCompose(inputCapabilityGeneration),
          onDirectInputToggle: _toggleLiveKeyboard,
          directInputEnabled: _liveKeyboard,
          enabled: canInput,
          quickCommands: quickCommands,
          onQuickCommandFire: (QuickCommand command) {
            _fireQuickCommand(command, inputCapabilityGeneration);
          },
          onQuickCommandEdit: _editQuickCommand,
        ),
      ],
    );
  }

  void _toggleLiveKeyboard() {
    setState(() {
      _liveKeyboard = !_liveKeyboard;
    });
  }

  StreamingInputEncoder _currentEncoder() {
    return StreamingInputEncoder(_streamingController.terminal);
  }

  void _sendLiteral(String text, int capabilityGeneration) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    _currentEncoder().sendLiteral(text);
  }

  void _sendSpecialKey(String tmuxKeyName, int capabilityGeneration) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    _currentEncoder().sendSpecialKey(tmuxKeyName);
  }

  void _sendPaste(String text, int capabilityGeneration) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    _currentEncoder().sendPaste(text);
  }

  void _sendEnter(int capabilityGeneration) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    _currentEncoder().sendEnter();
  }

  Future<void> _retryLive(int capabilityGeneration) async {
    if (!_hasCurrentRootCapability(capabilityGeneration) ||
        _deferForRootUnlock(_RootUnlockAction.openTerminal) ||
        _retryPending ||
        _closing) {
      return;
    }
    setState(() {
      _retryPending = true;
    });
    await _liveSupervisor?.retry();
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    setState(() {
      _retryPending = false;
    });
  }

  void _handleLiveAlternateBufferScroll(
    double deltaPixels,
    double fontScale,
    int capabilityGeneration,
  ) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    final TmuxLiveHistoryController? history = _liveHistoryController;
    if (history == null) {
      return;
    }
    final double lineHeight =
        StreamingTerminalView.baseFontSize *
        fontScale *
        StreamingTerminalView.lineHeightFactor;
    unawaited(
      _handleLiveHistoryDrag(
        history,
        deltaPixels,
        lineHeight,
        capabilityGeneration,
      ),
    );
  }

  Future<void> _handleLiveHistoryDrag(
    TmuxLiveHistoryController history,
    double deltaPixels,
    double lineHeight,
    int capabilityGeneration,
  ) async {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    await history.handleVerticalDrag(deltaPixels, lineHeight);
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
  }

  void _jumpLiveHistoryToBottom(int capabilityGeneration) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    final TmuxLiveHistoryController? history = _liveHistoryController;
    if (history == null) {
      return;
    }
    unawaited(
      _jumpLiveHistoryToBottomWithCapability(history, capabilityGeneration),
    );
  }

  Future<void> _jumpLiveHistoryToBottomWithCapability(
    TmuxLiveHistoryController history,
    int capabilityGeneration,
  ) async {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    await history.jumpToBottom();
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
  }

  // Opens terminal settings, then — only if the engine was flipped back to
  // classic capture while there — reopens the originating pane with the classic
  // console. Comparing before/after avoids replacing this stream when the engine
  // was already classic on entry (e.g. a still-loading preference) and the user
  // merely visited settings without changing it. A null pane target (a stream
  // opened without an originating pane) has nothing to switch back to.
  Future<void> _openTerminalSettings() async {
    if (!mounted || _closing || _settingsOverlayOpen) {
      return;
    }
    final ModalRoute<Object?>? sourceRoute = ModalRoute.of(context);
    if (sourceRoute == null || !sourceRoute.isCurrent) {
      return;
    }
    final TerminalEngine? before = ref
        .read(terminalSettingsProvider)
        .value
        ?.engine;
    if (!_isPaneLive) {
      _invalidateLiveRoute();
    }
    _settingsOverlayOpen = true;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const TerminalSettingsScreen(),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _settingsOverlayOpen = false;
        });
      }
    }
    if (!mounted) {
      return;
    }
    final PaneConsoleLaunchTarget? target = widget.paneTarget;
    final TerminalEngine? after = ref
        .read(terminalSettingsProvider)
        .value
        ?.engine;
    if (after == TerminalEngine.classicCapture &&
        after != before &&
        target != null &&
        target.canSwitchToCapture) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_isCurrentSourceRoute(sourceRoute)) {
          return;
        }

        unawaited(_closeThenReplaceWithCapture(sourceRoute, target));
      });
      return;
    }

    if (_isPaneLive) {
      if (_deferForRootUnlock(_RootUnlockAction.resumeLifecycle)) {
        return;
      }
      unawaited(_liveSupervisor?.handleLifecycle(AppLifecycleState.resumed));
      return;
    }
    _reopenAfterSettings();
  }

  // Opens the staged compose sheet. Its text is pasted into the terminal WITHOUT
  // an implicit Enter, so the user submits explicitly in the shell (the encoder
  // adds bracketed-paste framing only when the remote enabled DECSET 2004).
  void _openCompose(int capabilityGeneration) {
    if (!_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    unawaited(
      showTerminalComposeSheet(
        context: context,
        onSubmit: (String text) async {
          _sendPaste(text, capabilityGeneration);
        },
      ),
    );
  }

  // Fires a filled quick command: sends its stored text as a literal, then an
  // Enter only when the slot runs on send (mirrors the classic console). The bar
  // already routes empty taps to the editor, so the empty guard is defensive.
  void _fireQuickCommand(QuickCommand command, int capabilityGeneration) {
    if (command.isEmpty || !_hasCurrentRootCapability(capabilityGeneration)) {
      return;
    }
    _sendLiteral(command.text, capabilityGeneration);
    if (command.sendEnterAfter) {
      _sendEnter(capabilityGeneration);
    }
  }

  // Opens the quick-command editor and persists any save through the provider.
  void _editQuickCommand(QuickCommand command) {
    unawaited(
      showQuickCommandEditorSheet(
        context: context,
        command: command,
        onSave: (QuickCommand updated) {
          return ref.read(quickCommandsProvider.notifier).saveCommand(updated);
        },
      ),
    );
  }

  void _jumpToBottom() {
    if (!_scrollController.hasClients) {
      return;
    }
    _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
  }

  // Maps the sanitized session status to an optional banner shown above the
  // terminal. The last-rendered output stays visible underneath.
  _StreamingStatusBanner? _statusBanner(StreamingTerminalState streamState) {
    return switch (streamState.status) {
      StreamingTerminalStatus.failure => _StreamingStatusBanner(
        label: _failureLabel(streamState.failureKind),
        isError: true,
      ),
      StreamingTerminalStatus.closed => const _StreamingStatusBanner(
        label: 'Terminal disconnected',
        isError: false,
      ),
      StreamingTerminalStatus.idle ||
      StreamingTerminalStatus.connecting ||
      StreamingTerminalStatus.streaming => null,
    };
  }
}

enum _RootUnlockAction { openTerminal, resumeLifecycle, applyViewport }

// A root lock can arrive while layout and lifecycle callbacks interleave. This
// queue keeps only idempotent local intents for one atomic unlock snapshot.
final class _RootUnlockWork {
  final Set<_RootUnlockAction> _pending = <_RootUnlockAction>{};

  void defer(_RootUnlockAction action) {
    _pending.add(action);
  }

  _RootUnlockWorkSnapshot take() {
    final _RootUnlockWorkSnapshot snapshot = _RootUnlockWorkSnapshot(
      openTerminal: _pending.remove(_RootUnlockAction.openTerminal),
      resumeLifecycle: _pending.remove(_RootUnlockAction.resumeLifecycle),
      applyViewport: _pending.remove(_RootUnlockAction.applyViewport),
    );
    return snapshot;
  }
}

final class _RootUnlockWorkSnapshot {
  const _RootUnlockWorkSnapshot({
    required this.openTerminal,
    required this.resumeLifecycle,
    required this.applyViewport,
  });

  final bool openTerminal;
  final bool resumeLifecycle;
  final bool applyViewport;
}

final class _ViewportMeasurement {
  const _ViewportMeasurement({
    required this.terminal,
    required this.cols,
    required this.rows,
  });

  final Terminal terminal;
  final int cols;
  final int rows;
}

// Maps a sanitized failure kind to generic, leak-free copy. It never surfaces a
// host, session, command, or terminal payload — only a short, user-facing
// description of the failure category.
String _failureLabel(SshInteractiveFailureKind? kind) {
  return switch (kind) {
    SshInteractiveFailureKind.exited ||
    SshInteractiveFailureKind.disconnectedByUser ||
    SshInteractiveFailureKind.lifecycleClosed => 'Terminal session ended',
    SshInteractiveFailureKind.readFailed ||
    SshInteractiveFailureKind.writeFailed ||
    SshInteractiveFailureKind.resizeFailed => 'Terminal stream interrupted',
    SshInteractiveFailureKind.ptyOpenFailed ||
    SshInteractiveFailureKind.ptyRejected ||
    SshInteractiveFailureKind.unsupportedMode ||
    null => 'Terminal stream unavailable',
  };
}

class _StreamingStatusBanner extends StatelessWidget {
  const _StreamingStatusBanner({required this.label, required this.isError});

  final String label;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Color background = isError
        ? colorScheme.errorContainer
        : colorScheme.surfaceContainerHighest;
    final Color foreground = isError
        ? colorScheme.onErrorContainer
        : colorScheme.onSurfaceVariant;

    return Material(
      color: background,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: <Widget>[
            Icon(
              isError ? Icons.error_outline : Icons.info_outline,
              color: foreground,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(label, style: TextStyle(color: foreground)),
            ),
          ],
        ),
      ),
    );
  }
}

class _StreamingConsoleMessage extends StatelessWidget {
  const _StreamingConsoleMessage({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 40, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(message, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}
