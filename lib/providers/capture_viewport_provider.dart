import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_viewport_lease.dart';

/// Canonical tmux identifiers used only while a Capture viewport lease is open.
final class CaptureViewportTarget {
  const CaptureViewportTarget({required this.sessionId, required this.paneId});

  final String sessionId;
  final String paneId;

  @override
  bool operator ==(Object other) {
    return other is CaptureViewportTarget &&
        other.sessionId == sessionId &&
        other.paneId == paneId;
  }

  @override
  int get hashCode => Object.hash(sessionId, paneId);
}

/// Narrow lease port so viewport orchestration can be tested without a socket.
abstract interface class CaptureViewportLease {
  void resize(int cols, int rows);

  Future<void> release();
}

abstract interface class CaptureViewportLeaseService {
  Future<CaptureViewportLease> acquire(
    CaptureViewportTarget target,
    int cols,
    int rows,
  );
}

/// A sanitized failure surface. Transport and tmux details stay inside the
/// lower-level lease implementation and must never reach Capture UI state.
final class CaptureViewportException implements Exception {
  const CaptureViewportException();
}

final Provider<CaptureViewportLeaseService?>
captureViewportLeaseServiceProvider = Provider<CaptureViewportLeaseService?>((
  Ref ref,
) {
  final SshInteractiveClient? client = ref.watch(
    activeInteractiveClientProvider,
  );
  if (client == null) {
    return null;
  }

  return _TmuxCaptureViewportLeaseService(client);
});

final NotifierProvider<CaptureViewportController, CaptureViewportState>
captureViewportProvider =
    NotifierProvider<CaptureViewportController, CaptureViewportState>(
      CaptureViewportController.new,
    );

enum CaptureViewportStatus { idle, acquiring, active, failure }

final class CaptureViewportState {
  const CaptureViewportState._({
    required this.status,
    this.target,
    this.cols,
    this.rows,
  });

  const CaptureViewportState.idle()
    : this._(status: CaptureViewportStatus.idle);

  const CaptureViewportState.acquiring({required CaptureViewportTarget target})
    : this._(status: CaptureViewportStatus.acquiring, target: target);

  const CaptureViewportState.active({
    required CaptureViewportTarget target,
    required int cols,
    required int rows,
  }) : this._(
         status: CaptureViewportStatus.active,
         target: target,
         cols: cols,
         rows: rows,
       );

  const CaptureViewportState.failure({required CaptureViewportTarget target})
    : this._(status: CaptureViewportStatus.failure, target: target);

  final CaptureViewportStatus status;
  final CaptureViewportTarget? target;
  final int? cols;
  final int? rows;

  bool get hasActiveLease => status == CaptureViewportStatus.active;
}

/// Owns one Capture viewport lease. Its generation makes delayed acquisition
/// results harmless when a route, target, or lifecycle state has moved on.
final class CaptureViewportController extends Notifier<CaptureViewportState> {
  int _generation = 0;
  bool _disposed = false;
  CaptureViewportLease? _activeLease;
  CaptureViewportTarget? _activeTarget;
  ({int cols, int rows})? _activeGrid;
  CaptureViewportTarget? _acquiringTarget;
  ({int cols, int rows})? _pendingGrid;
  Future<void> _transition = Future<void>.value();

  @override
  CaptureViewportState build() {
    _disposed = false;
    ref.listen<CaptureViewportLeaseService?>(
      captureViewportLeaseServiceProvider,
      (
        CaptureViewportLeaseService? previous,
        CaptureViewportLeaseService? next,
      ) {
        if (previous != null && !identical(previous, next)) {
          unawaited(_releaseQuietly());
        }
      },
    );
    ref.onDispose(() {
      _disposed = true;
      unawaited(_releaseQuietly());
    });
    return const CaptureViewportState.idle();
  }

  /// Opens a fresh remote owner only after any previous owner's cleanup has
  /// acknowledged. A repeated measurement for the active target is a resize,
  /// never another first acquisition.
  Future<bool> acquire(CaptureViewportTarget target, int cols, int rows) {
    if (!TmuxCommands.isViewportGridValid(cols, rows) || _disposed) {
      return Future<bool>.value(false);
    }

    final CaptureViewportLease? activeLease = _activeLease;
    if (activeLease != null &&
        _activeTarget == target &&
        _acquiringTarget == null) {
      updateViewport(cols, rows);
      return Future<bool>.value(false);
    }

    if (_acquiringTarget == target) {
      _pendingGrid = (cols: cols, rows: rows);
      return Future<bool>.value(false);
    }

    final int generation = _generation += 1;
    _acquiringTarget = target;
    _pendingGrid = (cols: cols, rows: rows);
    state = CaptureViewportState.acquiring(target: target);
    return _enqueueTransition<bool>(
      () => _acquireAfterTransitions(target, cols, rows, generation),
    );
  }

  Future<bool> _acquireAfterTransitions(
    CaptureViewportTarget target,
    int cols,
    int rows,
    int generation,
  ) async {
    if (!_canPublish(generation, target)) {
      return false;
    }

    final CaptureViewportLease? activeLease = _activeLease;
    if (activeLease != null && _activeTarget == target) {
      final ({int cols, int rows}) grid =
          _pendingGrid ?? (cols: cols, rows: rows);
      final ({int cols, int rows})? activeGrid = _activeGrid;
      _acquiringTarget = null;
      _pendingGrid = null;
      _activeGrid = grid;
      state = CaptureViewportState.active(
        target: target,
        cols: grid.cols,
        rows: grid.rows,
      );
      if (activeGrid != grid) {
        activeLease.resize(grid.cols, grid.rows);
      }
      return true;
    }

    if (activeLease != null) {
      _activeLease = null;
      _activeTarget = null;
      _activeGrid = null;
      try {
        await activeLease.release();
      } on Object {
        if (_canPublish(generation, target)) {
          _acquiringTarget = null;
          _pendingGrid = null;
          state = CaptureViewportState.failure(target: target);
        }
        return false;
      }
    }

    if (!_canPublish(generation, target)) {
      return false;
    }

    final CaptureViewportLeaseService? service = ref.read(
      captureViewportLeaseServiceProvider,
    );
    if (service == null) {
      _acquiringTarget = null;
      _pendingGrid = null;
      state = CaptureViewportState.failure(target: target);
      return false;
    }

    try {
      final CaptureViewportLease lease = await service.acquire(
        target,
        cols,
        rows,
      );
      if (!_canPublish(generation, target)) {
        await _releaseLeaseQuietly(lease);
        return false;
      }

      final ({int cols, int rows}) grid =
          _pendingGrid ?? (cols: cols, rows: rows);
      _activeLease = lease;
      _activeTarget = target;
      _activeGrid = grid;
      _acquiringTarget = null;
      _pendingGrid = null;
      state = CaptureViewportState.active(
        target: target,
        cols: grid.cols,
        rows: grid.rows,
      );
      if (grid.cols != cols || grid.rows != rows) {
        lease.resize(grid.cols, grid.rows);
      }
      return true;
    } on Object {
      if (_canPublish(generation, target)) {
        _acquiringTarget = null;
        _pendingGrid = null;
        state = CaptureViewportState.failure(target: target);
      }
      return false;
    }
  }

  void updateViewport(int cols, int rows) {
    if (!TmuxCommands.isViewportGridValid(cols, rows) || _disposed) {
      return;
    }

    if (_acquiringTarget != null) {
      _pendingGrid = (cols: cols, rows: rows);
      return;
    }

    final CaptureViewportLease? lease = _activeLease;
    if (lease == null || state.status != CaptureViewportStatus.active) {
      return;
    }

    if (state.cols == cols && state.rows == rows) {
      return;
    }

    final CaptureViewportTarget? target = _activeTarget;
    if (target == null) {
      return;
    }
    state = CaptureViewportState.active(target: target, cols: cols, rows: rows);
    _activeGrid = (cols: cols, rows: rows);
    lease.resize(cols, rows);
  }

  Future<void> release({bool publishState = true}) {
    _generation += 1;
    _acquiringTarget = null;
    _pendingGrid = null;
    if (publishState && !_disposed) {
      state = const CaptureViewportState.idle();
    }
    return _enqueueTransition<void>(_releaseAfterTransitions);
  }

  Future<void> _releaseAfterTransitions() async {
    final CaptureViewportLease? lease = _activeLease;
    _activeLease = null;
    _activeTarget = null;
    _activeGrid = null;
    if (lease != null) {
      await lease.release();
    }
  }

  Future<T> _enqueueTransition<T>(Future<T> Function() operation) {
    final Future<T> scheduled = _transition.then<T>((_) => operation());
    _transition = scheduled.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return scheduled;
  }

  bool _canPublish(int generation, CaptureViewportTarget target) {
    return !_disposed &&
        generation == _generation &&
        _acquiringTarget == target;
  }

  Future<void> _releaseQuietly() async {
    try {
      await release();
    } on Object {
      return;
    }
  }

  Future<void> _releaseLeaseQuietly(CaptureViewportLease lease) async {
    try {
      await lease.release();
    } on Object {
      return;
    }
  }
}

final class _TmuxCaptureViewportLeaseService
    implements CaptureViewportLeaseService {
  _TmuxCaptureViewportLeaseService(SshInteractiveClient client)
    : _service = TmuxViewportLeaseService(client: client);

  final TmuxViewportLeaseService _service;

  @override
  Future<CaptureViewportLease> acquire(
    CaptureViewportTarget target,
    int cols,
    int rows,
  ) async {
    try {
      final TmuxViewportLease lease = await _service.acquire(
        sessionId: target.sessionId,
        paneId: target.paneId,
        cols: cols,
        rows: rows,
      );
      return _TmuxCaptureViewportLease(lease);
    } on TmuxViewportLeaseException {
      throw const CaptureViewportException();
    } on Object {
      throw const CaptureViewportException();
    }
  }
}

final class _TmuxCaptureViewportLease implements CaptureViewportLease {
  const _TmuxCaptureViewportLease(this._lease);

  final TmuxViewportLease _lease;

  @override
  Future<void> release() async {
    try {
      await _lease.release();
    } on TmuxViewportLeaseException {
      throw const CaptureViewportException();
    } on Object {
      throw const CaptureViewportException();
    }
  }

  @override
  void resize(int cols, int rows) {
    _lease.resize(cols, rows);
  }
}
