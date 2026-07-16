import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/providers/capture_viewport_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/pane_console_launcher.dart';
import 'package:telemux/services/terminal/adaptive_poll_interval.dart';
import 'package:telemux/widgets/terminal/keep_screen_on_scope.dart';
import 'package:telemux/widgets/terminal/pane_terminal_view.dart';
import 'package:telemux/widgets/terminal/quick_command_editor_sheet.dart';
import 'package:telemux/widgets/terminal/terminal_compose_sheet.dart';
import 'package:telemux/widgets/terminal/terminal_console_keys_bar.dart';
import 'package:telemux/widgets/terminal/terminal_floating_control.dart';
import 'package:telemux/widgets/terminal/terminal_follow_controller.dart';

class PaneConsoleScreen extends ConsumerStatefulWidget {
  const PaneConsoleScreen({
    required this.paneId,
    required this.sessionId,
    required this.sessionName,
    required this.display,
    this.visibleLineCount = 0,
    this.profileReference,
    super.key,
  });

  final String paneId;

  final String sessionId;

  // Display-only raw session name carried through engine switches.
  final String sessionName;

  final TmuxPaneTerminalDisplay display;
  final int visibleLineCount;

  // Opaque connection identity carried between Capture and Live routes. It is
  // never displayed or logged from this screen.
  final String? profileReference;

  @override
  ConsumerState<PaneConsoleScreen> createState() => _PaneConsoleScreenState();
}

class _PaneConsoleScreenState extends ConsumerState<PaneConsoleScreen>
    with WidgetsBindingObserver {
  // Decides how often the console re-captures the pane. It polls fast right
  // after the user types (so echo feels live) and backs off when idle. It is
  // recreated (not mutated) whenever the refresh-rate preset changes.
  AdaptivePollInterval _pollInterval = AdaptivePollInterval();
  Timer? _pollTimer;
  late final CaptureViewportController _captureViewportController;
  late final TmuxPaneTerminalController _terminalController;
  int _viewportRouteGeneration = 0;
  int _viewportRequestGeneration = 0;
  CaptureViewportTarget? _viewportTarget;
  bool _viewportLeaseActive = false;
  bool _viewportAcquiring = false;
  ({int cols, int rows})? _deferredViewport;
  bool _targetOpenDeferred = false;

  // Tracks the preset the current _pollInterval was built from, so the interval
  // is rebuilt only on an actual preset change (never on every build).
  TerminalRefreshRatePreset? _currentRefreshRate;

  // True while Capture may resume after a lifecycle transition. `hidden`,
  // `paused`, and `detached` revoke that capability; `inactive` alone does not.
  bool _appForegrounded = true;
  bool _rootAccessAllowed = false;
  int _rootAccessGeneration = 0;

  // Owns the terminal's follow/paused state so any input source (keys bar,
  // quick commands, live field, compose) can snap the view back to the live
  // tail via requestResume without reaching into the view's ScrollController.
  final TerminalFollowController _followController = TerminalFollowController();

  @override
  void initState() {
    super.initState();
    _captureViewportController = ref.read(captureViewportProvider.notifier);
    _terminalController = ref.read(tmuxPaneTerminalProvider.notifier);
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual<AppLockState>(
      appLockProvider,
      _handleRootLockChanged,
      fireImmediately: true,
    );
    ref.listenManual<CaptureViewportState>(captureViewportProvider, (
      CaptureViewportState? previous,
      CaptureViewportState next,
    ) {
      if (!next.hasActiveLease && _viewportLeaseActive) {
        _viewportLeaseActive = false;
        _viewportAcquiring = false;
        _pollTimer?.cancel();
        _pollTimer = null;
        if (mounted) {
          setState(() {});
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openTarget();
    });
  }

  @override
  void didUpdateWidget(PaneConsoleScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paneId != widget.paneId ||
        oldWidget.sessionId != widget.sessionId ||
        oldWidget.visibleLineCount != widget.visibleLineCount ||
        oldWidget.display != widget.display) {
      _invalidateViewportRoute();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _openTarget();
      });
    }
  }

  @override
  void dispose() {
    // Cancelling the poll timer here is critical: a self-rescheduling Timer that
    // outlives the widget would keep the pane capturing (and fail widget tests
    // with a pending-timer error).
    _pollTimer?.cancel();
    _pollTimer = null;
    _viewportRouteGeneration += 1;
    _viewportTarget = null;
    _targetOpenDeferred = false;
    _viewportLeaseActive = false;
    _viewportAcquiring = false;
    _terminalController.cancelActiveTargetOperations(publishState: false);
    unawaited(_releaseAfterDispose());
    _followController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final bool isBackground =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (isBackground) {
      if (!_appForegrounded) {
        return;
      }
      _appForegrounded = false;
      _suspendForRootLock();
      return;
    }
    if (state != AppLifecycleState.resumed || _appForegrounded) {
      return;
    }
    _appForegrounded = true;
    _resumeAfterRootUnlock();
  }

  bool get _canRunCaptureIo {
    return mounted && _appForegrounded && _rootAccessAllowed;
  }

  void _handleRootLockChanged(AppLockState? _, AppLockState next) {
    if (!next.isUnlocked) {
      _suspendForRootLock();
      return;
    }
    if (_rootAccessAllowed) {
      return;
    }
    _rootAccessAllowed = true;
    setState(() {
      _rootAccessGeneration += 1;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumeAfterRootUnlock();
    });
  }

  void _suspendForRootLock() {
    _rootAccessAllowed = false;
    _terminalController.cancelActiveTargetOperations();
    _pollTimer?.cancel();
    _pollTimer = null;
    if (!_viewportLeaseActive && !_viewportAcquiring) {
      _viewportRouteGeneration += 1;
      return;
    }
    unawaited(
      _releaseViewport(clearTarget: false, requestFreshMeasurement: false),
    );
  }

  void _resumeAfterRootUnlock() {
    if (!mounted || !_canRunCaptureIo) {
      return;
    }
    if (_targetOpenDeferred) {
      unawaited(_openTarget());
      return;
    }
    if (_viewportTarget == null) {
      return;
    }
    final ({int cols, int rows})? deferredViewport = _deferredViewport;
    if (deferredViewport != null) {
      _handleViewportChanged(deferredViewport.cols, deferredViewport.rows);
      return;
    }
    _requestFreshViewportMeasurement();
  }

  @override
  Widget build(BuildContext context) {
    final TmuxPaneTerminalState state = ref.watch(tmuxPaneTerminalProvider);
    final CaptureViewportState viewportState = ref.watch(
      captureViewportProvider,
    );
    final AsyncValue<TerminalSettings> settings = ref.watch(
      terminalSettingsProvider,
    );
    final TerminalInputMode inputMode =
        settings.value?.inputMode ?? state.inputMode;
    _syncPollIntervalPreset(settings.value?.refreshRate);
    // Never break rendering while the quick commands load/error: fall back to
    // four empty slots so the bar always has a full 1..4 slot list.
    final List<QuickCommand> quickCommands =
        ref.watch(quickCommandsProvider).value ??
        List<QuickCommand>.generate(4, (int i) => QuickCommand.empty(i + 1));
    final bool canRefresh =
        _canRunCaptureIo &&
        _viewportLeaseActive &&
        state.target != null &&
        !state.isCapturing &&
        !state.isPolling;
    // Enablement is deliberately decoupled from the transient capture flag so a
    // background poll/refresh can never wedge the bar (design R1).
    final bool canInput =
        _canRunCaptureIo &&
        _viewportLeaseActive &&
        state.target != null &&
        state.status != TmuxPaneTerminalStatus.disconnected;
    final bool keepScreenOn =
        settings.value?.keepScreenOn ?? TerminalSettings.defaultKeepScreenOn;

    return KeepScreenOnScope(
      enabled: keepScreenOn,
      child: Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Expanded(
              child: Stack(
                children: <Widget>[
                  // The terminal (plus any failure banner) now fills the full
                  // height; the top controls float over it as translucent discs
                  // instead of reserving an opaque strip (design R1).
                  Positioned.fill(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (_operationFailureLabel(state.failure)
                            case final String label)
                          _ConsoleFailureBanner(label: label),
                        Expanded(
                          child: PaneTerminalView(
                            content: state.content,
                            isLoading:
                                state.isCapturing ||
                                state.isPolling ||
                                viewportState.status ==
                                    CaptureViewportStatus.acquiring,
                            hasFailure:
                                state.status ==
                                    TmuxPaneTerminalStatus.failure ||
                                viewportState.status ==
                                    CaptureViewportStatus.failure,
                            emptyMessage: _emptyMessageFor(state.status),
                            failureMessage: 'Terminal output unavailable',
                            maxLineCount:
                                settings.value?.captureLines ??
                                TerminalSettings.defaultCaptureLines,
                            fontScale: settings.value?.fontSize.scale ?? 1.0,
                            followController: _followController,
                            onViewportChanged: _handleViewportChanged,
                            viewportRequestGeneration:
                                _viewportRequestGeneration,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: <Widget>[
                          TerminalFloatingControlBar(
                            children: <Widget>[
                              TerminalFloatingControl(
                                child: terminalFloatingIconButton(
                                  key: const ValueKey<String>(
                                    'console-back-button',
                                  ),
                                  icon: Icons.arrow_back,
                                  tooltip: 'Back',
                                  onPressed: () {
                                    unawaited(Navigator.of(context).maybePop());
                                  },
                                ),
                              ),
                              TerminalFloatingControl(
                                child: _PaneInfoMenu(display: widget.display),
                              ),
                            ],
                          ),
                          const Spacer(),
                          TerminalFloatingControlBar(
                            children: <Widget>[
                              TerminalFloatingControl(
                                child: terminalFloatingIconButton(
                                  key: const ValueKey<String>(
                                    'console-settings-button',
                                  ),
                                  icon: Icons.settings_outlined,
                                  tooltip: 'Terminal settings',
                                  onPressed: () =>
                                      unawaited(_openTerminalSettings()),
                                ),
                              ),
                              TerminalFloatingControl(
                                child: terminalFloatingIconButton(
                                  key: const ValueKey<String>(
                                    'console-refresh-button',
                                  ),
                                  icon: Icons.refresh_outlined,
                                  tooltip: 'Refresh console',
                                  onPressed: canRefresh
                                      ? () {
                                          unawaited(
                                            ref
                                                .read(
                                                  tmuxPaneTerminalProvider
                                                      .notifier,
                                                )
                                                .captureActivePane(),
                                          );
                                        }
                                      : null,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // The keys bar is the bottom-most child so the default Scaffold
            // keyboard resize shrinks the terminal and lets the bar (and its
            // live field) ride above the soft keyboard (design R6).
            TerminalConsoleKeysBar(
              key: ValueKey<String>(
                'terminal-console-keys-$_rootAccessGeneration',
              ),
              onKeyPressed: _sendLiteral,
              onSpecialKeyPressed: _sendRawKey,
              onInputTap: _openCompose,
              onDirectInputToggle: () => _toggleDirectInput(inputMode),
              directInputEnabled: inputMode == TerminalInputMode.directKey,
              enabled: canInput,
              quickCommands: quickCommands,
              onQuickCommandFire: _fireQuickCommand,
              onQuickCommandEdit: _editQuickCommand,
            ),
          ],
        ),
      ),
      ),
    );
  }

  // Rebuilds the adaptive poll interval when the refresh-rate preset changes so
  // the new cadence applies live. Mutating a plain field mid-build is safe (it
  // is not setState/markNeedsBuild); only the one-shot timer re-arm is deferred
  // out of build. It is a no-op when the preset is unchanged, so it never resets
  // the poll cycle on unrelated rebuilds.
  void _syncPollIntervalPreset(TerminalRefreshRatePreset? preset) {
    if (preset == null || preset == _currentRefreshRate) {
      return;
    }
    _currentRefreshRate = preset;
    _pollInterval = AdaptivePollInterval(
      fast: preset.active,
      idle: preset.idle,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduleNextPoll();
    });
  }

  void _sendLiteral(String literal) {
    if (!_canRunCaptureIo) {
      return;
    }
    // Any dispatched input returns the terminal to Following and snaps to the
    // bottom so the user sees the result of what they just sent.
    _followController.requestResume();
    _pollInterval.markActivity();
    unawaited(ref.read(tmuxPaneTerminalProvider.notifier).sendLiteral(literal));
  }

  void _sendRawKey(String tmuxKeyName) {
    if (!_canRunCaptureIo) {
      return;
    }
    _followController.requestResume();
    _pollInterval.markActivity();
    unawaited(
      ref.read(tmuxPaneTerminalProvider.notifier).sendRawKey(tmuxKeyName),
    );
  }

  // Fires a filled quick command: sends its stored text via the same protected
  // paste path the compose sheet uses, then (if enabled) an Enter as a separate
  // step. The confirmation SnackBar shows only the short label, never the text.
  Future<void> _fireQuickCommand(QuickCommand command) async {
    // Defensive: the bar already routes empty taps to the editor.
    if (command.isEmpty || !_canRunCaptureIo) {
      return;
    }
    final int rootAccessGeneration = _rootAccessGeneration;
    _followController.requestResume();
    _pollInterval.markActivity();
    await ref.read(tmuxPaneTerminalProvider.notifier).sendText(command.text);
    if (!_canContinueQuickCommand(rootAccessGeneration)) {
      return;
    }
    if (command.sendEnterAfter) {
      await ref.read(tmuxPaneTerminalProvider.notifier).sendRawKey('Enter');
    }
    if (!_canContinueQuickCommand(rootAccessGeneration)) {
      return;
    }
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Sent ${command.displayLabel}')));
  }

  bool _canContinueQuickCommand(int rootAccessGeneration) {
    return _canRunCaptureIo && _rootAccessGeneration == rootAccessGeneration;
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

  // Opens the staged compose sheet (live mode off). Its text is routed to the
  // protected/paste send path via `sendText`.
  void _openCompose() {
    if (!_canRunCaptureIo) {
      return;
    }
    final int rootAccessGeneration = _rootAccessGeneration;
    unawaited(
      showTerminalComposeSheet(
        context: context,
        onSubmit: (String text) {
          if (!_canContinueQuickCommand(rootAccessGeneration)) {
            return Future<void>.value();
          }
          // Submitting staged text is a dispatched input too: return to the
          // live tail and mark activity so the fast poll tick reflects the
          // pasted text right after the sheet closes (the trailing capture is
          // now fire-and-forget, so the poll loop provides the echo).
          _followController.requestResume();
          _pollInterval.markActivity();
          return ref.read(tmuxPaneTerminalProvider.notifier).sendText(text);
        },
      ),
    );
  }

  // Flips the persisted input mode (live `directKey` <-> staged `protected`).
  void _toggleDirectInput(TerminalInputMode currentMode) {
    final TerminalInputMode next = currentMode == TerminalInputMode.directKey
        ? TerminalInputMode.protected
        : TerminalInputMode.directKey;
    unawaited(ref.read(terminalSettingsProvider.notifier).saveInputMode(next));
  }

  // Terminal Settings is the sole UI that changes the persisted pane engine.
  // On return, replace only this source route when that setting changed.
  Future<void> _openTerminalSettings() async {
    final ModalRoute<Object?>? sourceRoute = ModalRoute.of(context);
    if (sourceRoute == null || !sourceRoute.isCurrent) {
      return;
    }
    final TerminalEngine? before = ref
        .read(terminalSettingsProvider)
        .value
        ?.engine;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const TerminalSettingsScreen(),
      ),
    );
    if (!mounted ||
        !identical(ModalRoute.of(context), sourceRoute) ||
        !sourceRoute.isCurrent) {
      return;
    }
    final TerminalEngine? after = ref
        .read(terminalSettingsProvider)
        .value
        ?.engine;
    if (after == TerminalEngine.liveStream && after != before) {
      unawaited(_replaceWithLive(sourceRoute: sourceRoute));
    }
  }

  PaneConsoleLaunchTarget _launchTarget() {
    return PaneConsoleLaunchTarget(
      paneId: widget.paneId,
      sessionId: widget.sessionId,
      sessionName: widget.sessionName,
      visibleLineCount: widget.visibleLineCount,
      display: widget.display,
      profileReference: widget.profileReference,
    );
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    if (!_canRunCaptureIo || !_viewportLeaseActive) {
      return;
    }
    _pollTimer = Timer(_pollInterval.nextInterval(), _pollTick);
  }

  // Self-rescheduling poll tick: refreshes the pane while the screen is live and
  // foregrounded, then arms the next tick. It never captures per keystroke — the
  // adaptive interval controls the cadence instead.
  void _pollTick() {
    if (!_canRunCaptureIo || !_viewportLeaseActive) {
      return;
    }
    final TmuxPaneTerminalState state = ref.read(tmuxPaneTerminalProvider);
    final bool canPoll =
        state.target != null &&
        state.status != TmuxPaneTerminalStatus.disconnected &&
        !state.isCapturing &&
        !state.isPolling;
    if (canPoll) {
      unawaited(
        ref
            .read(tmuxPaneTerminalProvider.notifier)
            .captureActivePane(polling: true),
      );
    }
    _scheduleNextPoll();
  }

  Future<void> _replaceWithLive({ModalRoute<Object?>? sourceRoute}) async {
    final ModalRoute<Object?>? route = sourceRoute ?? ModalRoute.of(context);
    if (route == null || !route.isCurrent) {
      return;
    }

    await _releaseViewport(clearTarget: true, requestFreshMeasurement: false);
    if (!mounted ||
        !identical(ModalRoute.of(context), route) ||
        !route.isCurrent) {
      return;
    }
    await Navigator.of(context).pushReplacement<void, void>(
      paneConsoleRoute(TerminalEngine.liveStream, _launchTarget()),
    );
  }

  Future<void> _openTarget() async {
    if (!mounted) {
      return;
    }

    _targetOpenDeferred = true;
    _terminalController.cancelActiveTargetOperations();
    final int generation = _viewportRouteGeneration += 1;
    _viewportTarget = null;
    _deferredViewport = null;
    _viewportLeaseActive = false;
    _viewportAcquiring = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    try {
      await _captureViewportController.release();
    } on Object {
      return;
    }
    if (!mounted || generation != _viewportRouteGeneration) {
      return;
    }

    final TmuxPaneTerminalTarget target = TmuxPaneTerminalTarget(
      sessionId: widget.sessionId,
      paneId: widget.paneId,
      display: widget.display,
      visibleLineCount: widget.visibleLineCount,
    );
    _viewportTarget = CaptureViewportTarget(
      sessionId: target.sessionId,
      paneId: target.paneId,
    );
    _targetOpenDeferred = false;
    ref.read(tmuxPaneTerminalProvider.notifier).selectTarget(target);
    _requestFreshViewportMeasurement();
  }

  void _invalidateViewportRoute() {
    _terminalController.cancelActiveTargetOperations(publishState: false);
    _viewportRouteGeneration += 1;
    _viewportTarget = null;
    _deferredViewport = null;
    _viewportLeaseActive = false;
    _viewportAcquiring = false;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _handleViewportChanged(int cols, int rows) {
    if (!mounted || cols <= 0 || rows <= 0 || cols > 500 || rows > 500) {
      return;
    }
    _deferredViewport = (cols: cols, rows: rows);
    if (!_canRunCaptureIo) {
      return;
    }
    final CaptureViewportTarget? target = _viewportTarget;
    if (target == null) {
      return;
    }

    if (_viewportLeaseActive || _viewportAcquiring) {
      _captureViewportController.updateViewport(cols, rows);
      return;
    }

    _viewportAcquiring = true;
    final int generation = _viewportRouteGeneration;
    unawaited(_acquireViewport(target, cols, rows, generation));
  }

  Future<void> _acquireViewport(
    CaptureViewportTarget target,
    int cols,
    int rows,
    int generation,
  ) async {
    final bool acquired = await _captureViewportController.acquire(
      target,
      cols,
      rows,
    );
    if (!mounted ||
        generation != _viewportRouteGeneration ||
        !_canRunCaptureIo ||
        _viewportTarget != target) {
      if (acquired) {
        unawaited(_captureViewportController.release());
      }
      return;
    }
    _viewportAcquiring = false;
    if (!acquired) {
      setState(() {});
      return;
    }

    _viewportLeaseActive = true;
    setState(() {});
    await ref.read(tmuxPaneTerminalProvider.notifier).captureActivePane();
    if (!mounted ||
        generation != _viewportRouteGeneration ||
        !_canRunCaptureIo ||
        !_viewportLeaseActive ||
        _viewportTarget != target) {
      return;
    }
    _scheduleNextPoll();
  }

  Future<void> _releaseViewport({
    required bool clearTarget,
    required bool requestFreshMeasurement,
  }) async {
    _terminalController.cancelActiveTargetOperations();
    _viewportRouteGeneration += 1;
    _viewportLeaseActive = false;
    _viewportAcquiring = false;
    if (clearTarget) {
      _viewportTarget = null;
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    if (mounted && requestFreshMeasurement) {
      setState(() {
        _viewportRequestGeneration += 1;
      });
    }
    try {
      await _captureViewportController.release();
    } on Object {
      return;
    }
  }

  Future<void> _releaseAfterDispose() async {
    try {
      await _captureViewportController.release(publishState: false);
    } on Object {
      return;
    }
  }

  void _requestFreshViewportMeasurement() {
    if (!_canRunCaptureIo || _viewportTarget == null) {
      return;
    }
    setState(() {
      _viewportRequestGeneration += 1;
    });
  }
}

// Read-only breadcrumb menu. It surfaces the pane/session/window labels as an
// informational popup (design R2) rather than a switcher: the entries are not
// selectable and changing panes is done elsewhere.
class _PaneInfoMenu extends StatelessWidget {
  const _PaneInfoMenu({required this.display});

  final TmuxPaneTerminalDisplay display;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<void>(
      key: const ValueKey<String>('console-info-menu'),
      icon: const Icon(Icons.info_outline),
      iconSize: TerminalFloatingControl.iconSize,
      iconColor: TerminalFloatingControl.iconColor,
      padding: EdgeInsets.zero,
      tooltip: 'Pane details',
      itemBuilder: (BuildContext context) {
        return <PopupMenuEntry<void>>[
          _breadcrumbItem(context, caption: 'Pane', value: display.paneLabel),
          _breadcrumbItem(
            context,
            caption: 'Session',
            value: display.sessionLabel,
          ),
          _breadcrumbItem(
            context,
            caption: 'Window',
            value: display.windowLabel,
          ),
        ];
      },
    );
  }

  PopupMenuEntry<void> _breadcrumbItem(
    BuildContext context, {
    required String caption,
    required String value,
  }) {
    final ThemeData theme = Theme.of(context);

    return PopupMenuItem<void>(
      enabled: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            caption,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _ConsoleFailureBanner extends StatelessWidget {
  const _ConsoleFailureBanner({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return Material(
      color: colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: <Widget>[
            Icon(Icons.error_outline, color: colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(color: colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _emptyMessageFor(TmuxPaneTerminalStatus status) {
  return switch (status) {
    TmuxPaneTerminalStatus.disconnected => 'No active SSH session',
    TmuxPaneTerminalStatus.idle ||
    TmuxPaneTerminalStatus.loading => 'Loading terminal',
    TmuxPaneTerminalStatus.ready ||
    TmuxPaneTerminalStatus.failure => 'No terminal output',
  };
}

String? _operationFailureLabel(TmuxPaneTerminalFailure? failure) {
  return switch (failure?.kind) {
    TmuxPaneTerminalFailureKind.inputUnavailable ||
    TmuxPaneTerminalFailureKind.inputFailed => 'Text was not sent',
    TmuxPaneTerminalFailureKind.keyUnavailable ||
    TmuxPaneTerminalFailureKind.keyFailed => 'Special key was not sent',
    TmuxPaneTerminalFailureKind.captureFailed || null => null,
  };
}
