import 'dart:async';

import '../ssh/ssh_exec_client.dart';

enum TmuxLiveHistoryFailureKind { unavailable }

/// Translates pane-targeted Live history drags into bounded copy-mode actions.
/// It intentionally exposes no command, output, or tmux target in failures.
final class TmuxLiveHistoryController {
  TmuxLiveHistoryController({
    required this._client,
    required String sessionId,
    required String paneId,
    required this.routeGeneration,
    required this._currentRouteGeneration,
    this.timeout = const Duration(seconds: 5),
  }) : _sessionId = _requireCanonicalId(sessionId, prefix: r'$'),
       _paneId = _requireCanonicalId(paneId, prefix: '%'),
       assert(timeout > Duration.zero);

  static const int maxLineOperationsPerRequest = 64;

  final SshExecClient _client;
  final String _sessionId;
  final String _paneId;
  final int routeGeneration;
  final int Function() _currentRouteGeneration;
  final Duration timeout;
  final StreamController<TmuxLiveHistoryFailureKind> _failures =
      StreamController<TmuxLiveHistoryFailureKind>.broadcast();
  final StreamController<bool> _awayFromTailChanges =
      StreamController<bool>.broadcast();

  Future<void>? _draining;
  Future<void>? _disposing;
  double _fractionalLines = 0;
  int _pendingLineOperations = 0;
  int _ownedLineDistance = 0;
  bool _pendingJumpToBottom = false;
  bool _returningToTail = false;
  bool _copyModeActive = false;
  bool _ownsCopyMode = false;
  bool _disposed = false;
  TmuxLiveHistoryFailureKind? _failure;

  Stream<TmuxLiveHistoryFailureKind> get failures => _failures.stream;

  /// Emits when TeleMux's own copy-mode leaves or returns to the live tail.
  /// User-owned copy-mode is intentionally never represented as away from tail.
  Stream<bool> get awayFromTailChanges => _awayFromTailChanges.stream;

  TmuxLiveHistoryFailureKind? get failure => _failure;

  bool get isAwayFromTail =>
      !_disposed && _copyModeActive && _ownsCopyMode && _ownedLineDistance > 0;

  Future<void> handleVerticalDrag(double deltaPixels, double lineHeight) {
    if (_disposed) {
      return Future<void>.value();
    }
    if (_pendingJumpToBottom || _returningToTail) {
      return _draining ?? Future<void>.value();
    }
    if (!_isCurrentRoute()) {
      _publishFailure();
      return Future<void>.value();
    }
    if (!deltaPixels.isFinite || !lineHeight.isFinite || lineHeight <= 0) {
      return Future<void>.value();
    }

    // Pointer movement follows the content under the finger: a downward drag
    // opens older tmux history, while an upward drag returns toward the tail.
    _fractionalLines += deltaPixels / lineHeight;
    final int wholeLines = _fractionalLines.truncate();
    if (wholeLines == 0) {
      return Future<void>.value();
    }

    _fractionalLines -= wholeLines;
    _pendingLineOperations = (_pendingLineOperations + wholeLines)
        .clamp(-maxLineOperationsPerRequest, maxLineOperationsPerRequest)
        .toInt();
    return _startDrain();
  }

  Future<void> dispose() {
    final Future<void>? existingDisposal = _disposing;
    if (existingDisposal != null) {
      return existingDisposal;
    }

    _disposed = true;
    _pendingLineOperations = 0;
    _fractionalLines = 0;
    _pendingJumpToBottom = false;
    final Future<void> disposal = _releaseOwnedCopyMode();
    _disposing = disposal;
    return disposal;
  }

  Future<void> _startDrain() {
    final Future<void>? existingDrain = _draining;
    if (existingDrain != null) {
      return existingDrain;
    }

    late final Future<void> drain;
    drain = _drain().whenComplete(() {
      if (identical(_draining, drain)) {
        _draining = null;
      }
    });
    _draining = drain;
    return drain;
  }

  Future<void> _drain() async {
    while (!_disposed) {
      if (!_isCurrentRoute()) {
        _clearPendingActions();
        _publishFailure();
        return;
      }

      if (_pendingJumpToBottom) {
        _pendingJumpToBottom = false;
        _returningToTail = true;
        final bool returnedToTail;
        try {
          returnedToTail = await _returnOwnedCopyModeToTail();
        } finally {
          _returningToTail = false;
        }
        if (!returnedToTail) {
          _clearPendingActions();
          return;
        }
        continue;
      }

      if (_pendingLineOperations == 0) {
        return;
      }

      final int operation = _takePendingOperation();
      final bool succeeded = operation > 0
          ? await _scrollUp(operation)
          : await _scrollDown(-operation);
      if (!succeeded) {
        _clearPendingActions();
        return;
      }
    }
  }

  /// Cancels only copy-mode created by this controller, returning the attached
  /// pane to its live tail after any in-flight gesture command finishes.
  Future<void> jumpToBottom() {
    if (_disposed || !isAwayFromTail || _returningToTail) {
      return _draining ?? Future<void>.value();
    }

    _pendingLineOperations = 0;
    _fractionalLines = 0;
    _pendingJumpToBottom = true;
    return _startDrain();
  }

  int _takePendingOperation() {
    final int operation = _pendingLineOperations
        .clamp(-maxLineOperationsPerRequest, maxLineOperationsPerRequest)
        .toInt();
    _pendingLineOperations -= operation;
    return operation;
  }

  void _clearPendingActions() {
    _pendingLineOperations = 0;
    _fractionalLines = 0;
    _pendingJumpToBottom = false;
    _returningToTail = false;
  }

  Future<bool> _scrollUp(int lineCount) async {
    if (!_copyModeActive) {
      final _CopyModeStatus? status = await _queryCopyModeStatus();
      if (status == null || _disposed) {
        return false;
      }

      if (status == _CopyModeStatus.inactive) {
        final bool entered = await _executeMutation(
          _enterAndScrollCommand(lineCount),
        );
        if (!entered) {
          return false;
        }
        _copyModeActive = true;
        _ownsCopyMode = true;
        _ownedLineDistance += lineCount;
        _publishAwayFromTailChange();
        return true;
      }
      _copyModeActive = true;
    }

    final bool scrolled = await _executeMutation(_scrollUpCommand(lineCount));
    if (scrolled && _ownsCopyMode) {
      _ownedLineDistance += lineCount;
      _publishAwayFromTailChange();
    }
    return scrolled;
  }

  Future<bool> _scrollDown(int lineCount) async {
    if (!_copyModeActive) {
      return true;
    }

    if (!_ownsCopyMode) {
      return _executeMutation(_scrollDownCommand(lineCount));
    }

    final int linesToTail = lineCount < _ownedLineDistance
        ? lineCount
        : _ownedLineDistance;
    if (linesToTail > 0 &&
        !await _executeMutation(_scrollDownCommand(linesToTail))) {
      return false;
    }
    _ownedLineDistance -= linesToTail;
    if (_ownedLineDistance > 0) {
      return true;
    }

    final bool cancelled = await _executeMutation(_cancelCopyModeCommand());
    if (cancelled) {
      _copyModeActive = false;
      _ownsCopyMode = false;
      _publishAwayFromTailChange();
    }
    return cancelled;
  }

  Future<bool> _returnOwnedCopyModeToTail() async {
    if (!_ownsCopyMode) {
      return true;
    }

    final bool cancelled = await _executeMutation(_cancelCopyModeCommand());
    if (cancelled) {
      _ownedLineDistance = 0;
      _copyModeActive = false;
      _ownsCopyMode = false;
      _publishAwayFromTailChange();
    }
    return cancelled;
  }

  Future<_CopyModeStatus?> _queryCopyModeStatus() async {
    final SshExecOutput? output = await _execute(_copyModeQueryCommand());
    if (_disposed) {
      return null;
    }
    if (!_isCurrentRoute() || output == null) {
      _publishFailure();
      return null;
    }

    final String status = output.stdout.trim();
    if (status == _whenCopyModeIs('0')) {
      return _CopyModeStatus.inactive;
    }
    if (status == _whenCopyModeIs('1')) {
      return _CopyModeStatus.active;
    }
    return _invalidCopyModeStatus();
  }

  Future<bool> _executeMutation(String command) async {
    if (!_isCurrentRoute()) {
      _publishFailure();
      return false;
    }

    final SshExecOutput? output = await _execute(command);
    if (!_isCurrentRoute() || output == null) {
      _publishFailure();
      return false;
    }
    return true;
  }

  Future<SshExecOutput?> _execute(String command) async {
    try {
      final SshExecOutput output = await _client.executeForOutput(
        command,
        timeout: timeout,
        maxStdoutBytes: 128,
        maxStderrBytes: 128,
      );
      return output.succeeded ? output : null;
    } on Object {
      return null;
    }
  }

  Future<void> _releaseOwnedCopyMode() async {
    final Future<void>? drain = _draining;
    if (drain != null) {
      await drain;
    }

    if (_ownsCopyMode && _isCurrentRoute()) {
      final SshExecOutput? output = await _execute(_cancelCopyModeCommand());
      if (output == null && _isCurrentRoute()) {
        _publishFailure();
      }
    }
    _ownsCopyMode = false;
    _copyModeActive = false;
    _ownedLineDistance = 0;
    _publishAwayFromTailChange();
    await _failures.close();
    await _awayFromTailChanges.close();
  }

  _CopyModeStatus? _invalidCopyModeStatus() {
    _publishFailure();
    return null;
  }

  String _whenCopyModeIs(String mode) => '$_sessionId|$_paneId|$mode';

  String _copyModeQueryCommand() {
    return 'tmux display-message -p -t ${_shellQuote(_paneId)} '
        "'#{session_id}|#{pane_id}|#{pane_in_mode}'";
  }

  String _enterAndScrollCommand(int lineCount) {
    return _targetCheckedCommand(
      expectedMode: 0,
      action:
          'tmux copy-mode -t ${_shellQuote(_paneId)} && '
          'tmux send-keys -t ${_shellQuote(_paneId)} '
          '-X -N $lineCount scroll-up',
    );
  }

  String _scrollUpCommand(int lineCount) {
    return _targetCheckedCommand(
      expectedMode: 1,
      action:
          'tmux send-keys -t ${_shellQuote(_paneId)} '
          '-X -N $lineCount scroll-up',
    );
  }

  String _scrollDownCommand(int lineCount) {
    return _targetCheckedCommand(
      expectedMode: 1,
      action:
          'tmux send-keys -t ${_shellQuote(_paneId)} '
          '-X -N $lineCount scroll-down',
    );
  }

  String _cancelCopyModeCommand() {
    return _targetCheckedCommand(
      expectedMode: 1,
      action: 'tmux send-keys -t ${_shellQuote(_paneId)} -X cancel',
    );
  }

  String _targetCheckedCommand({
    required int expectedMode,
    required String action,
  }) {
    final String expected = _whenCopyModeIs('$expectedMode');
    return 'state=\$(tmux display-message -p -t ${_shellQuote(_paneId)} '
        "'#{session_id}|#{pane_id}|#{pane_in_mode}' 2>/dev/null) || exit 1; "
        'test "\$state" = ${_shellQuote(expected)} || exit 1; $action';
  }

  bool _isCurrentRoute() {
    try {
      return _currentRouteGeneration() == routeGeneration;
    } on Object {
      return false;
    }
  }

  void _publishFailure() {
    _failure = TmuxLiveHistoryFailureKind.unavailable;
    if (!_failures.isClosed) {
      _failures.add(TmuxLiveHistoryFailureKind.unavailable);
    }
  }

  void _publishAwayFromTailChange() {
    if (!_awayFromTailChanges.isClosed) {
      _awayFromTailChanges.add(isAwayFromTail);
    }
  }

  static String _requireCanonicalId(String value, {required String prefix}) {
    final RegExp pattern = RegExp('^${RegExp.escape(prefix)}[0-9]+\$');
    if (!pattern.hasMatch(value)) {
      throw ArgumentError.value(
        value,
        'value',
        'Expected a canonical tmux id.',
      );
    }
    return value;
  }

  static String _shellQuote(String value) {
    return "'${value.replaceAll("'", "'\"'\"'")}'";
  }
}

enum _CopyModeStatus { inactive, active }
