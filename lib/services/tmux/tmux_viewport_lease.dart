import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../ssh/ssh_interactive_client.dart';
import 'tmux_commands.dart';

enum TmuxViewportLeaseFailureKind {
  invalidTarget,
  invalidViewport,
  ptyOpenFailed,
  ptyRejected,
  readyTimeout,
  protocolRejected,
  remoteRejected,
  streamEnded,
  cleanupTimeout,
  cleanupFailed,
}

/// A sanitized Capture lease failure. It intentionally carries no command,
/// target, output, or transport data because those values are sensitive.
final class TmuxViewportLeaseException implements Exception {
  const TmuxViewportLeaseException(this.kind);

  final TmuxViewportLeaseFailureKind kind;

  @override
  String toString() {
    return 'TmuxViewportLeaseException(${kind.name})';
  }
}

/// Opens one owner-guarded remote wrapper on an existing authenticated SSH
/// client. The wrapper owns all tmux snapshots; this service retains only the
/// PTY needed to send bounded geometry updates and release that wrapper.
final class TmuxViewportLeaseService {
  TmuxViewportLeaseService({
    required SshInteractiveClient client,
    this.readyTimeout = const Duration(seconds: 10),
    this.cleanupTimeout = const Duration(seconds: 2),
    this.resizeDebounce = const Duration(milliseconds: 150),
  }) : _client = client,
       assert(readyTimeout > Duration.zero),
       assert(cleanupTimeout > Duration.zero),
       assert(resizeDebounce >= Duration.zero);

  final SshInteractiveClient _client;
  final Duration readyTimeout;
  final Duration cleanupTimeout;
  final Duration resizeDebounce;
  Future<void> _acquisitionQueue = Future<void>.value();
  TmuxViewportLease? _activeLease;

  static final List<int> _readyFrame = utf8.encode(
    '${TmuxCommands.captureViewportLeaseReadyMarker}\n',
  );
  static final List<int> _failureFrame = utf8.encode(
    '${TmuxCommands.captureViewportLeaseFailureMarker}\n',
  );
  static final int _maximumReadyFrameLength =
      _readyFrame.length > _failureFrame.length
      ? _readyFrame.length
      : _failureFrame.length;

  Future<TmuxViewportLease> acquire({
    required String sessionId,
    required String paneId,
    required int cols,
    required int rows,
  }) async {
    if (!TmuxCommands.isViewportGridValid(cols, rows)) {
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.invalidViewport,
      );
    }

    final String command;
    try {
      command = TmuxCommands.captureViewportLease(
        sessionId: sessionId,
        paneId: paneId,
        cols: cols,
        rows: rows,
      );
    } on ArgumentError {
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.invalidTarget,
      );
    }

    final Future<TmuxViewportLease> acquisition = _acquisitionQueue.then(
      (_) => _openLease(command, cols: cols, rows: rows),
    );
    _acquisitionQueue = acquisition.then<void>(
      (TmuxViewportLease lease) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return acquisition;
  }

  Future<TmuxViewportLease> _openLease(
    String command, {
    required int cols,
    required int rows,
  }) async {
    final TmuxViewportLease? activeLease = _activeLease;
    if (activeLease != null) {
      try {
        await activeLease.release();
      } on TmuxViewportLeaseException {
        rethrow;
      } on Object {
        throw const TmuxViewportLeaseException(
          TmuxViewportLeaseFailureKind.cleanupFailed,
        );
      }
    }

    final SshShellSession session;
    try {
      session = await _client.openCommand(
        command,
        pty: SshPtyConfig(cols: cols, rows: rows),
      );
    } on SshInteractiveException catch (error) {
      throw TmuxViewportLeaseException(_failureFromSsh(error.kind));
    } on Object {
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.ptyOpenFailed,
      );
    }

    final _ReadyResult ready = await _waitForReady(session);
    if (ready.failureKind != null) {
      await _closeQuietly(session);
      throw TmuxViewportLeaseException(ready.failureKind!);
    }

    final _ReadyHandshake handshake = ready.handshake!;
    if (!handshake.canPublish) {
      await _closeQuietly(session);
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.protocolRejected,
      );
    }
    final TmuxViewportLease lease = TmuxViewportLease._(
      session: session,
      resizeDebounce: resizeDebounce,
      cleanupTimeout: cleanupTimeout,
      outputSubscription: handshake.outputSubscription,
      onReleased: _clearActiveLease,
    );
    _activeLease = lease;
    return lease;
  }

  void _clearActiveLease(TmuxViewportLease lease) {
    if (identical(_activeLease, lease)) {
      _activeLease = null;
    }
  }

  Future<_ReadyResult> _waitForReady(SshShellSession session) async {
    final Completer<_ReadyResult> result = Completer<_ReadyResult>();
    final List<int> pending = <int>[];
    late final StreamSubscription<Uint8List> subscription;
    late final _ReadyHandshake handshake;
    bool retainSubscription = false;

    void completeFailure(TmuxViewportLeaseFailureKind failureKind) {
      handshake.reject(failureKind);
      if (!result.isCompleted) {
        result.complete(_ReadyResult(failureKind));
      }
    }

    void completeReady() {
      if (handshake.canPublish && !result.isCompleted) {
        result.complete(_ReadyResult.ready(handshake));
      }
    }

    subscription = session.output.listen(
      (Uint8List bytes) {
        if (handshake.failureKind != null) {
          return;
        }

        if (handshake.readyReceived) {
          completeFailure(TmuxViewportLeaseFailureKind.protocolRejected);
          return;
        }

        if (pending.length + bytes.length > _maximumReadyFrameLength) {
          completeFailure(TmuxViewportLeaseFailureKind.protocolRejected);
          return;
        }

        pending.addAll(bytes);
        if (_framesMatch(pending, _readyFrame)) {
          handshake.markReady();
          Timer.run(completeReady);
          return;
        }
        if (_framesMatch(pending, _failureFrame)) {
          completeFailure(TmuxViewportLeaseFailureKind.remoteRejected);
          return;
        }
        if (!_isFramePrefix(pending, _readyFrame) &&
            !_isFramePrefix(pending, _failureFrame)) {
          completeFailure(TmuxViewportLeaseFailureKind.protocolRejected);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        completeFailure(TmuxViewportLeaseFailureKind.protocolRejected);
      },
      onDone: () {
        completeFailure(TmuxViewportLeaseFailureKind.streamEnded);
      },
      cancelOnError: false,
    );
    handshake = _ReadyHandshake(subscription);

    try {
      final _ReadyResult ready = await result.future.timeout(
        readyTimeout,
        onTimeout: () =>
            const _ReadyResult(TmuxViewportLeaseFailureKind.readyTimeout),
      );
      if (ready.failureKind == null && ready.handshake!.canPublish) {
        retainSubscription = true;
      } else if (ready.failureKind == null) {
        return _ReadyResult(
          ready.handshake!.failureKind ??
              TmuxViewportLeaseFailureKind.protocolRejected,
        );
      }
      return ready;
    } finally {
      if (!retainSubscription) {
        try {
          await subscription.cancel();
        } on Object {
          // The lease is still closed on acquisition failure even when a local
          // stream cancellation observes a transport error.
        }
      }
    }
  }

  static bool _framesMatch(List<int> value, List<int> frame) {
    if (value.length != frame.length) {
      return false;
    }

    return _isFramePrefix(value, frame);
  }

  static bool _isFramePrefix(List<int> value, List<int> frame) {
    if (value.length > frame.length) {
      return false;
    }

    for (int index = 0; index < value.length; index += 1) {
      if (value[index] != frame[index]) {
        return false;
      }
    }
    return true;
  }

  Future<void> _closeQuietly(SshShellSession session) async {
    final Future<void> remoteDone;
    try {
      remoteDone = session.done;
    } on Object {
      return;
    }
    try {
      final Future<void> closeRequest = session.close();
      unawaited(_ignoreCloseFailure(closeRequest));
    } on Object {
      return;
    }
    try {
      await remoteDone.timeout(cleanupTimeout);
    } on Object {
      return;
    }
  }

  Future<void> _ignoreCloseFailure(Future<void> closeRequest) async {
    try {
      await closeRequest;
    } on Object {
      return;
    }
  }

  TmuxViewportLeaseFailureKind _failureFromSsh(
    SshInteractiveFailureKind failure,
  ) {
    return switch (failure) {
      SshInteractiveFailureKind.ptyRejected =>
        TmuxViewportLeaseFailureKind.ptyRejected,
      _ => TmuxViewportLeaseFailureKind.ptyOpenFailed,
    };
  }
}

/// Holds a ready remote wrapper. Only decimal grid messages are written to its
/// stdin; the wrapper validates them again before changing tmux state.
final class TmuxViewportLease {
  TmuxViewportLease._({
    required SshShellSession session,
    required Duration resizeDebounce,
    required Duration cleanupTimeout,
    required StreamSubscription<Uint8List> outputSubscription,
    required void Function(TmuxViewportLease lease) onReleased,
  }) : _session = session,
       _resizeDebounce = resizeDebounce,
       _cleanupTimeout = cleanupTimeout,
       _outputSubscription = outputSubscription,
       _onReleased = onReleased {
    _watchForUnexpectedOutput();
  }

  final SshShellSession _session;
  final Duration _resizeDebounce;
  final Duration _cleanupTimeout;
  final StreamSubscription<Uint8List> _outputSubscription;
  final void Function(TmuxViewportLease lease) _onReleased;
  Timer? _resizeTimer;
  ({int cols, int rows})? _pendingGrid;
  Future<void>? _releaseFuture;

  void resize(int cols, int rows) {
    if (_releaseFuture != null ||
        !TmuxCommands.isViewportGridValid(cols, rows)) {
      return;
    }

    _pendingGrid = (cols: cols, rows: rows);
    _resizeTimer?.cancel();
    _resizeTimer = Timer(_resizeDebounce, _sendPendingGrid);
  }

  Future<void> release() {
    final Future<void>? existing = _releaseFuture;
    if (existing != null) {
      return existing;
    }

    _resizeTimer?.cancel();
    _resizeTimer = null;
    _pendingGrid = null;
    final Future<void> releaseFuture = _closeAfterRemoteCleanup();
    _releaseFuture = releaseFuture;
    return releaseFuture;
  }

  void _watchForUnexpectedOutput() {
    void releaseLease() {
      unawaited(_releaseAfterUnexpectedOutput());
    }

    _outputSubscription.onData((Uint8List _) {
      releaseLease();
    });
    _outputSubscription.onError((Object error, StackTrace stackTrace) {
      releaseLease();
    });
    _outputSubscription.onDone(releaseLease);
  }

  void _sendPendingGrid() {
    _resizeTimer = null;
    final ({int cols, int rows})? grid = _pendingGrid;
    _pendingGrid = null;
    if (grid == null || _releaseFuture != null) {
      return;
    }

    try {
      _session.write(
        Uint8List.fromList(ascii.encode('${grid.cols} ${grid.rows}\n')),
      );
    } on Object {
      // A broken PTY cannot safely retain a remote owner. Closing it signals
      // the wrapper's TERM/EXIT cleanup without exposing transport details.
      unawaited(_releaseAfterUnexpectedOutput());
    }
  }

  Future<void> _releaseAfterUnexpectedOutput() async {
    try {
      await release();
    } on TmuxViewportLeaseException {
      return;
    }
  }

  Future<void> _closeAfterRemoteCleanup() async {
    try {
      await _outputSubscription.cancel();
    } on Object {
      // The remote owner must still be closed when local stream cleanup fails.
    }

    final Future<void> remoteDone;
    try {
      remoteDone = _session.done;
    } on Object {
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.cleanupFailed,
      );
    }
    try {
      final Future<void> closeRequest = _session.close();
      unawaited(_ignoreCloseFailure(closeRequest));
    } on Object {
      // Completion is the acknowledgement; a close race can still end cleanly.
    }

    try {
      await remoteDone.timeout(_cleanupTimeout);
      _onReleased(this);
    } on TimeoutException {
      unawaited(_clearWhenRemoteDone(remoteDone));
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.cleanupTimeout,
      );
    } on Object {
      throw const TmuxViewportLeaseException(
        TmuxViewportLeaseFailureKind.cleanupFailed,
      );
    }
  }

  Future<void> _ignoreCloseFailure(Future<void> closeRequest) async {
    try {
      await closeRequest;
    } on Object {
      return;
    }
  }

  Future<void> _clearWhenRemoteDone(Future<void> remoteDone) async {
    try {
      await remoteDone;
    } on Object {
      return;
    }
    _onReleased(this);
  }
}

final class _ReadyResult {
  const _ReadyResult(this.failureKind) : handshake = null;

  const _ReadyResult.ready(this.handshake) : failureKind = null;

  final TmuxViewportLeaseFailureKind? failureKind;
  final _ReadyHandshake? handshake;
}

final class _ReadyHandshake {
  _ReadyHandshake(this.outputSubscription);

  final StreamSubscription<Uint8List> outputSubscription;
  TmuxViewportLeaseFailureKind? failureKind;
  bool readyReceived = false;

  bool get canPublish => readyReceived && failureKind == null;

  void markReady() {
    readyReceived = true;
  }

  void reject(TmuxViewportLeaseFailureKind value) {
    failureKind ??= value;
  }
}
