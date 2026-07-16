import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_key_input.dart';
import 'package:telemux/services/tmux/tmux_key_sender.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/services/tmux/tmux_paste_ssh_executor.dart';
import 'package:telemux/services/tmux/tmux_terminal_input_sender.dart';
import 'package:telemux/services/tmux/tmux_workspace_service.dart';

typedef TmuxTerminalInputSenderFactory =
    TmuxTerminalInputSender Function(SshExecClient client);

typedef TmuxPaneTerminalKeySenderFactory =
    TmuxKeySender Function(SshExecClient client);

final Provider<TmuxTerminalInputSenderFactory?>
tmuxTerminalInputSenderFactoryProvider =
    Provider<TmuxTerminalInputSenderFactory?>((Ref ref) {
      return (SshExecClient client) {
        return TmuxTerminalInputSender(client: client);
      };
    });

final Provider<TmuxPaneTerminalKeySenderFactory?>
tmuxPaneTerminalKeySenderFactoryProvider =
    Provider<TmuxPaneTerminalKeySenderFactory?>((Ref ref) {
      return (SshExecClient client) {
        return TmuxKeySender(client: client);
      };
    });

final NotifierProvider<TmuxPaneTerminalController, TmuxPaneTerminalState>
tmuxPaneTerminalProvider =
    NotifierProvider<TmuxPaneTerminalController, TmuxPaneTerminalState>(
      TmuxPaneTerminalController.new,
    );

enum TmuxPaneTerminalStatus { disconnected, idle, loading, ready, failure }

enum TmuxPaneTerminalFailureKind {
  captureFailed,
  inputUnavailable,
  inputFailed,
  keyUnavailable,
  keyFailed,
}

final class TmuxPaneTerminalFailure {
  const TmuxPaneTerminalFailure({
    required this.kind,
    this.workspaceFailureKind,
    this.inputFailureKind,
    this.keySendFailureKind,
    this.exitCode,
  });

  factory TmuxPaneTerminalFailure.fromWorkspace(TmuxWorkspaceFailure failure) {
    return TmuxPaneTerminalFailure(
      kind: TmuxPaneTerminalFailureKind.captureFailed,
      workspaceFailureKind: failure.kind,
      exitCode: failure.exitCode,
    );
  }

  factory TmuxPaneTerminalFailure.fromInput(
    TmuxTerminalInputException failure,
  ) {
    return TmuxPaneTerminalFailure(
      kind: TmuxPaneTerminalFailureKind.inputFailed,
      inputFailureKind: failure.kind,
      exitCode: failure.exitCode,
    );
  }

  factory TmuxPaneTerminalFailure.fromKeySend(TmuxKeySendException failure) {
    return TmuxPaneTerminalFailure(
      kind: TmuxPaneTerminalFailureKind.keyFailed,
      keySendFailureKind: failure.kind,
      exitCode: failure.exitCode,
    );
  }

  final TmuxPaneTerminalFailureKind kind;
  final TmuxWorkspaceFailureKind? workspaceFailureKind;
  final TmuxTerminalInputFailureKind? inputFailureKind;
  final TmuxKeySendFailureKind? keySendFailureKind;
  final int? exitCode;

  @override
  String toString() {
    final int? code = exitCode;
    if (code == null) {
      return 'Tmux pane terminal failed: ${kind.name}';
    }

    return 'Tmux pane terminal failed: ${kind.name} (exitCode: $code)';
  }
}

final class TmuxPaneTerminalTarget {
  const TmuxPaneTerminalTarget({
    required this.sessionId,
    required this.paneId,
    required this.display,
    this.visibleLineCount = 0,
  });

  final String sessionId;
  final String paneId;
  final TmuxPaneTerminalDisplay display;
  final int visibleLineCount;
}

final class TmuxPaneTerminalDisplay {
  const TmuxPaneTerminalDisplay({
    required this.sessionLabel,
    required this.windowLabel,
    required this.paneLabel,
  });

  final String sessionLabel;
  final String windowLabel;
  final String paneLabel;
}

final class TmuxPaneTerminalState {
  TmuxPaneTerminalState._({
    required this.status,
    required this.inputMode,
    this.target,
    this.content,
    this.failure,
    this.isCapturing = false,
    this.isPolling = false,
    this.isSendingInput = false,
    this.isSendingKey = false,
  });

  factory TmuxPaneTerminalState.disconnected() {
    return TmuxPaneTerminalState._(
      status: TmuxPaneTerminalStatus.disconnected,
      inputMode: TerminalInputMode.directKey,
    );
  }

  factory TmuxPaneTerminalState.idle({
    TerminalInputMode inputMode = TerminalInputMode.directKey,
  }) {
    return TmuxPaneTerminalState._(
      status: TmuxPaneTerminalStatus.idle,
      inputMode: inputMode,
    );
  }

  final TmuxPaneTerminalStatus status;
  final TmuxPaneTerminalTarget? target;
  final TmuxPaneContent? content;
  final TerminalInputMode inputMode;
  final TmuxPaneTerminalFailure? failure;
  final bool isCapturing;
  final bool isPolling;
  final bool isSendingInput;
  final bool isSendingKey;

  TmuxPaneTerminalState copyWith({
    TmuxPaneTerminalStatus? status,
    Object? target = _unset,
    Object? content = _unset,
    TerminalInputMode? inputMode,
    Object? failure = _unset,
    bool? isCapturing,
    bool? isPolling,
    bool? isSendingInput,
    bool? isSendingKey,
  }) {
    return TmuxPaneTerminalState._(
      status: status ?? this.status,
      target: target == _unset
          ? this.target
          : target as TmuxPaneTerminalTarget?,
      content: content == _unset ? this.content : content as TmuxPaneContent?,
      inputMode: inputMode ?? this.inputMode,
      failure: failure == _unset
          ? this.failure
          : failure as TmuxPaneTerminalFailure?,
      isCapturing: isCapturing ?? this.isCapturing,
      isPolling: isPolling ?? this.isPolling,
      isSendingInput: isSendingInput ?? this.isSendingInput,
      isSendingKey: isSendingKey ?? this.isSendingKey,
    );
  }
}

final class TmuxPaneTerminalController extends Notifier<TmuxPaneTerminalState> {
  int _targetGeneration = 0;
  int _captureGeneration = 0;
  int _inputGeneration = 0;
  bool _disposed = false;
  bool _pollInFlight = false;
  int? _pollCaptureGeneration;
  bool _postInputCapturePending = false;

  @override
  TmuxPaneTerminalState build() {
    _disposed = false;
    _invalidateAllOperations();
    ref.onDispose(() {
      _disposed = true;
      _invalidateAllOperations();
    });

    final SshExecClient? client = ref.watch(tmuxWorkspaceExecClientProvider);
    if (client == null) {
      return TmuxPaneTerminalState.disconnected();
    }

    final TerminalInputMode? mode = ref
        .read(terminalSettingsProvider)
        .value
        ?.inputMode;
    return TmuxPaneTerminalState.idle(
      inputMode: mode ?? TerminalInputMode.directKey,
    );
  }

  /// Selects a Capture target without sending a network request. The screen
  /// calls [captureActivePane] only after its viewport lease is ready.
  void selectTarget(TmuxPaneTerminalTarget target) {
    _invalidateTarget();
    if (ref.read(tmuxWorkspaceExecClientProvider) == null) {
      state = TmuxPaneTerminalState.disconnected();
      return;
    }

    state = state.copyWith(
      status: TmuxPaneTerminalStatus.idle,
      target: target,
      content: null,
      inputMode:
          ref.read(terminalSettingsProvider).value?.inputMode ??
          TerminalInputMode.directKey,
      failure: null,
      isCapturing: false,
      isPolling: false,
      isSendingInput: false,
      isSendingKey: false,
    );
  }

  /// Compatibility entry point for callers that do not use a viewport lease.
  /// Capture UI uses [selectTarget] followed by [captureActivePane] instead.
  Future<void> open(TmuxPaneTerminalTarget target) async {
    selectTarget(target);
    final int targetGeneration = _targetGeneration;
    final TerminalInputMode inputMode = await _currentInputMode();
    if (!_canWriteTargetResult(targetGeneration: targetGeneration)) {
      return;
    }
    state = state.copyWith(inputMode: inputMode);
    await captureActivePane();
  }

  Future<void> captureActivePane({bool polling = false}) async {
    final TmuxPaneTerminalTarget? target = state.target;
    if (target == null) {
      return;
    }

    if (polling &&
        (_pollInFlight || state.isSendingInput || state.isSendingKey)) {
      _postInputCapturePending =
          _postInputCapturePending ||
          state.isSendingInput ||
          state.isSendingKey;
      return;
    }

    await _captureTarget(
      target,
      targetGeneration: _targetGeneration,
      polling: polling,
      clearContentBeforeCapture: !polling,
    );
  }

  Future<void> sendText(String text) async {
    final int inputGeneration = _inputGeneration += 1;
    final SshExecClient? client = ref.read(tmuxWorkspaceExecClientProvider);
    final TmuxTerminalInputSenderFactory? factory = ref.read(
      tmuxTerminalInputSenderFactoryProvider,
    );
    final TmuxPaneTerminalTarget? target = state.target;
    if (client == null || target == null) {
      state = TmuxPaneTerminalState.disconnected();
      return;
    }

    if (factory == null) {
      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.inputUnavailable,
        ),
        isCapturing: false,
        isPolling: false,
        isSendingInput: false,
        isSendingKey: false,
      );
      return;
    }

    final TerminalInputMode inputMode = await _currentInputMode();
    if (!_canWriteInputResult(
      inputGeneration: inputGeneration,
      client: client,
      target: target,
    )) {
      return;
    }

    // Starting a text send also clears the key-send flag (and `sendKeyChord`
    // mirrors this). A superseded operation returns without clearing its own
    // flag; because each input kind only ever resets its own flag on success,
    // resetting the sibling flag here is what keeps a superseded send of the
    // other kind from leaving its in-flight flag pinned true and wedging the
    // input bar.
    state = state.copyWith(
      inputMode: inputMode,
      failure: null,
      isSendingInput: true,
      isSendingKey: false,
      isCapturing: false,
      isPolling: false,
    );
    final TmuxInputOperationGuard operationGuard = _inputOperationGuard(
      inputGeneration: inputGeneration,
      client: client,
      target: target,
    );

    try {
      await factory(client).sendText(
        target.paneId,
        text,
        inputMode,
        operationGuard: operationGuard,
      );
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(isSendingInput: false);
      _postInputCapturePending = false;
      // Resolve the send the instant the text lands: the trailing pane capture
      // is fire-and-forget so a slow exec-channel capture can never wedge the
      // caller (compose sheet spinner / live input). The poll loop refreshes the
      // pane, and the generation guards inside `_captureTarget` still drop this
      // capture if a newer op supersedes it.
      unawaited(
        _captureTarget(
          target,
          targetGeneration: _targetGeneration,
          inputGeneration: inputGeneration,
          polling: false,
          clearContentBeforeCapture: false,
        ),
      );
    } on TmuxInputOperationCancelled {
      return;
    } on TmuxTerminalInputException catch (error) {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: TmuxPaneTerminalFailure.fromInput(error),
        isSendingInput: false,
      );
      _postInputCapturePending = false;
    } on Object {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.inputFailed,
          inputFailureKind: TmuxTerminalInputFailureKind.executeFailed,
        ),
        isSendingInput: false,
      );
      _postInputCapturePending = false;
    }
  }

  Future<void> sendKeyChord(TmuxKeyChord chord) async {
    final int inputGeneration = _inputGeneration += 1;
    final SshExecClient? client = ref.read(tmuxWorkspaceExecClientProvider);
    final TmuxPaneTerminalKeySenderFactory? factory = ref.read(
      tmuxPaneTerminalKeySenderFactoryProvider,
    );
    final TmuxPaneTerminalTarget? target = state.target;
    if (client == null || target == null) {
      state = TmuxPaneTerminalState.disconnected();
      return;
    }

    if (factory == null) {
      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.keyUnavailable,
        ),
        isCapturing: false,
        isPolling: false,
        isSendingKey: false,
        isSendingInput: false,
      );
      return;
    }

    // Mirror of `sendText`: clearing the text-send flag when a key chord starts
    // keeps a superseded text send from leaving `isSendingInput` pinned true
    // after it returns without clearing it.
    state = state.copyWith(
      failure: null,
      isSendingKey: true,
      isSendingInput: false,
      isCapturing: false,
      isPolling: false,
    );
    final TmuxInputOperationGuard operationGuard = _inputOperationGuard(
      inputGeneration: inputGeneration,
      client: client,
      target: target,
    );

    try {
      await factory(
        client,
      ).sendKeyChord(target.paneId, chord, operationGuard: operationGuard);
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(isSendingKey: false);
      _postInputCapturePending = false;
      // Fire-and-forget the trailing capture (mirrors `sendText`): the key send
      // resolves immediately so nothing blocks on a slow capture. Generation
      // guards inside `_captureTarget` still drop a superseded capture.
      unawaited(
        _captureTarget(
          target,
          targetGeneration: _targetGeneration,
          inputGeneration: inputGeneration,
          polling: false,
          clearContentBeforeCapture: false,
        ),
      );
    } on TmuxInputOperationCancelled {
      return;
    } on TmuxKeySendException catch (error) {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: TmuxPaneTerminalFailure.fromKeySend(error),
        isSendingKey: false,
      );
      _postInputCapturePending = false;
    } on Object {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.keyFailed,
          keySendFailureKind: TmuxKeySendFailureKind.executeFailed,
        ),
        isSendingKey: false,
      );
      _postInputCapturePending = false;
    }
  }

  // Fire-and-forget literal keystroke stream for the live keys bar. Unlike
  // `sendText`, it never awaits a trailing pane capture — the adaptive poll loop
  // provides echo — so it only toggles the in-flight flag and surfaces a failure
  // if the send throws. It always uses the direct (`send-keys -l`) path.
  Future<void> sendLiteral(String text) async {
    final int inputGeneration = _inputGeneration += 1;
    final SshExecClient? client = ref.read(tmuxWorkspaceExecClientProvider);
    final TmuxTerminalInputSenderFactory? factory = ref.read(
      tmuxTerminalInputSenderFactoryProvider,
    );
    final TmuxPaneTerminalTarget? target = state.target;
    if (client == null || target == null) {
      state = TmuxPaneTerminalState.disconnected();
      return;
    }

    if (factory == null) {
      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.inputUnavailable,
        ),
        isSendingInput: false,
        isSendingKey: false,
      );
      return;
    }

    // Clear the sibling key-send flag on start (mirrors `sendText`) so a
    // superseded key send can never orphan its flag; the fire-and-forget send
    // leaves any background capture flags untouched because it owns no capture.
    state = state.copyWith(
      failure: null,
      isSendingInput: true,
      isSendingKey: false,
    );
    final TmuxInputOperationGuard operationGuard = _inputOperationGuard(
      inputGeneration: inputGeneration,
      client: client,
      target: target,
    );

    try {
      await factory(client).sendText(
        target.paneId,
        text,
        TerminalInputMode.directKey,
        operationGuard: operationGuard,
      );
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(isSendingInput: false);
    } on TmuxInputOperationCancelled {
      return;
    } on TmuxTerminalInputException catch (error) {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: TmuxPaneTerminalFailure.fromInput(error),
        isSendingInput: false,
      );
    } on Object {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.inputFailed,
          inputFailureKind: TmuxTerminalInputFailureKind.executeFailed,
        ),
        isSendingInput: false,
      );
    }
  }

  // Fire-and-forget raw tmux key send for the live keys bar (e.g. `C-c`,
  // `S-Enter`, `BTab`, `Up`). Like `sendLiteral`, it never awaits a trailing
  // capture and only surfaces a failure if the send throws.
  Future<void> sendRawKey(String tmuxKeyName) async {
    final int inputGeneration = _inputGeneration += 1;
    final SshExecClient? client = ref.read(tmuxWorkspaceExecClientProvider);
    final TmuxPaneTerminalKeySenderFactory? factory = ref.read(
      tmuxPaneTerminalKeySenderFactoryProvider,
    );
    final TmuxPaneTerminalTarget? target = state.target;
    if (client == null || target == null) {
      state = TmuxPaneTerminalState.disconnected();
      return;
    }

    if (factory == null) {
      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.keyUnavailable,
        ),
        isSendingKey: false,
        isSendingInput: false,
      );
      return;
    }

    // Mirror of `sendLiteral`: clear the sibling text-send flag on start.
    state = state.copyWith(
      failure: null,
      isSendingKey: true,
      isSendingInput: false,
    );
    final TmuxInputOperationGuard operationGuard = _inputOperationGuard(
      inputGeneration: inputGeneration,
      client: client,
      target: target,
    );

    try {
      await factory(client).sendRawKeyName(
        target.paneId,
        tmuxKeyName,
        operationGuard: operationGuard,
      );
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(isSendingKey: false);
    } on TmuxInputOperationCancelled {
      return;
    } on TmuxKeySendException catch (error) {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: TmuxPaneTerminalFailure.fromKeySend(error),
        isSendingKey: false,
      );
    } on Object {
      if (!_canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      )) {
        return;
      }

      state = state.copyWith(
        failure: const TmuxPaneTerminalFailure(
          kind: TmuxPaneTerminalFailureKind.keyFailed,
          keySendFailureKind: TmuxKeySendFailureKind.executeFailed,
        ),
        isSendingKey: false,
      );
    }
  }

  void clearOnDisconnect() {
    _invalidateAllOperations();
    state = TmuxPaneTerminalState.disconnected();
  }

  // Makes every outstanding capture/input callback stale before the screen
  // releases its viewport lease. The target is retained so a foregrounded
  // screen can acquire a fresh lease and capture the same pane again.
  void cancelActiveTargetOperations({bool publishState = true}) {
    _invalidateTarget();
    if (!publishState ||
        state.status == TmuxPaneTerminalStatus.disconnected ||
        state.target == null) {
      return;
    }

    state = state.copyWith(
      status: state.content == null
          ? TmuxPaneTerminalStatus.idle
          : TmuxPaneTerminalStatus.ready,
      failure: null,
      isCapturing: false,
      isPolling: false,
      isSendingInput: false,
      isSendingKey: false,
    );
  }

  Future<void> _captureTarget(
    TmuxPaneTerminalTarget target, {
    required int targetGeneration,
    int? inputGeneration,
    required bool polling,
    required bool clearContentBeforeCapture,
  }) async {
    if (_disposed) {
      return;
    }

    final SshExecClient? client = ref.read(tmuxWorkspaceExecClientProvider);
    if (client == null) {
      state = TmuxPaneTerminalState.disconnected();
      return;
    }

    final int captureGeneration = _captureGeneration += 1;
    if (polling) {
      _pollInFlight = true;
      _pollCaptureGeneration = captureGeneration;
    } else {
      _pollInFlight = false;
      _pollCaptureGeneration = null;
    }

    state = state.copyWith(
      status: state.status == TmuxPaneTerminalStatus.idle
          ? TmuxPaneTerminalStatus.loading
          : state.status,
      content: clearContentBeforeCapture ? null : _unset,
      failure: null,
      isCapturing: !polling,
      isPolling: polling,
    );

    final TmuxPaneCaptureResult result = await _capturePane(client, target);
    _clearPollingCapture(captureGeneration);

    if (!_canWriteCaptureResult(
      captureGeneration: captureGeneration,
      targetGeneration: targetGeneration,
      inputGeneration: inputGeneration,
      client: client,
      target: target,
    )) {
      return;
    }

    switch (result) {
      case TmuxPaneCaptureSuccess(:final content):
        state = state.copyWith(
          status: TmuxPaneTerminalStatus.ready,
          content: content,
          failure: null,
          isCapturing: false,
          isPolling: false,
        );
      case TmuxPaneCaptureFailure(:final failure):
        state = state.copyWith(
          status: TmuxPaneTerminalStatus.failure,
          content: polling ? _unset : null,
          failure: TmuxPaneTerminalFailure.fromWorkspace(failure),
          isCapturing: false,
          isPolling: false,
        );
    }

    if (_postInputCapturePending && !_disposed && state.target == target) {
      _postInputCapturePending = false;
      await _captureTarget(
        target,
        targetGeneration: _targetGeneration,
        inputGeneration: inputGeneration,
        polling: false,
        clearContentBeforeCapture: false,
      );
    }
  }

  Future<TmuxPaneCaptureResult> _capturePane(
    SshExecClient client,
    TmuxPaneTerminalTarget target,
  ) async {
    try {
      final TmuxWorkspaceService service = ref.read(
        tmuxWorkspaceServiceFactoryProvider,
      )(client);
      // Capture depth is user-configurable; the byte cap scales with it so a
      // large capture (with -e escapes) never trips the stdout limit.
      final int captureLines =
          ref.read(terminalSettingsProvider).value?.captureLines ??
          TmuxCommands.paneConsoleLineLimit;
      return await service.capturePane(
        target.paneId,
        visibleLineCount: target.visibleLineCount,
        lineLimit: captureLines,
        maxStdoutBytes: TmuxWorkspaceService.maxStdoutBytesForCaptureLines(
          captureLines,
        ),
      );
    } on Object {
      return const TmuxPaneCaptureFailure(
        TmuxWorkspaceFailure(kind: TmuxWorkspaceFailureKind.executeFailed),
      );
    }
  }

  Future<TerminalInputMode> _currentInputMode() async {
    final TerminalInputMode? current = ref
        .read(terminalSettingsProvider)
        .value
        ?.inputMode;
    if (current != null) {
      return current;
    }

    try {
      final TerminalSettings settings = await ref.read(
        terminalSettingsProvider.future,
      );
      return settings.inputMode;
    } on Object {
      return TerminalInputMode.directKey;
    }
  }

  bool _canWriteCaptureResult({
    required int captureGeneration,
    required int targetGeneration,
    int? inputGeneration,
    required SshExecClient client,
    required TmuxPaneTerminalTarget target,
  }) {
    final int? capturedInputGeneration = inputGeneration;

    return !_disposed &&
        captureGeneration == _captureGeneration &&
        targetGeneration == _targetGeneration &&
        (capturedInputGeneration == null ||
            capturedInputGeneration == _inputGeneration) &&
        ref.read(tmuxWorkspaceExecClientProvider) == client &&
        state.status != TmuxPaneTerminalStatus.disconnected &&
        state.target == target;
  }

  bool _canWriteInputResult({
    required int inputGeneration,
    required SshExecClient client,
    required TmuxPaneTerminalTarget target,
  }) {
    return !_disposed &&
        inputGeneration == _inputGeneration &&
        ref.read(tmuxWorkspaceExecClientProvider) == client &&
        state.status != TmuxPaneTerminalStatus.disconnected &&
        state.target == target;
  }

  TmuxInputOperationGuard _inputOperationGuard({
    required int inputGeneration,
    required SshExecClient client,
    required TmuxPaneTerminalTarget target,
  }) {
    return _TmuxPaneInputOperationGuard(() {
      return _canWriteInputResult(
        inputGeneration: inputGeneration,
        client: client,
        target: target,
      );
    });
  }

  bool _canWriteTargetResult({required int targetGeneration}) {
    return !_disposed &&
        targetGeneration == _targetGeneration &&
        ref.read(tmuxWorkspaceExecClientProvider) != null;
  }

  int _invalidateTarget() {
    _targetGeneration += 1;
    _captureGeneration += 1;
    _inputGeneration += 1;
    _pollInFlight = false;
    _pollCaptureGeneration = null;
    _postInputCapturePending = false;
    return _targetGeneration;
  }

  void _invalidateAllOperations() {
    _targetGeneration += 1;
    _captureGeneration += 1;
    _inputGeneration += 1;
    _pollInFlight = false;
    _pollCaptureGeneration = null;
    _postInputCapturePending = false;
  }

  void _clearPollingCapture(int captureGeneration) {
    if (_pollCaptureGeneration != captureGeneration) {
      return;
    }

    _pollInFlight = false;
    _pollCaptureGeneration = null;
  }
}

const Object _unset = Object();

final class _TmuxPaneInputOperationGuard implements TmuxInputOperationGuard {
  const _TmuxPaneInputOperationGuard(this._isActive);

  @override
  bool get isActive => _isActive();

  final bool Function() _isActive;
}
