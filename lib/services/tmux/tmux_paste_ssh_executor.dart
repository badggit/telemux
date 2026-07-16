import 'dart:async';

import '../ssh/ssh_exec_client.dart';
import 'tmux_commands.dart';

/// Identifies one user-input operation that may be invalidated while its SSH
/// channel is still being established or drained.
abstract interface class TmuxInputOperationGuard {
  bool get isActive;
}

final class TmuxInputOperationCancelled implements Exception {
  const TmuxInputOperationCancelled();
}

enum TmuxPasteFailureKind {
  executeFailed,
  stdinWriteFailed,
  stdinCloseFailed,
  timeout,
  waitFailed,
  nonZeroExit,
}

final class TmuxPasteExecutionResult {
  const TmuxPasteExecutionResult({
    required this.exitCode,
    required this.pastedByteCount,
    required this.bracketedPaste,
    required this.stdoutByteCount,
    required this.stderrByteCount,
  }) : assert(pastedByteCount >= 0),
       assert(stdoutByteCount >= 0),
       assert(stderrByteCount >= 0);

  final int? exitCode;
  final int pastedByteCount;
  final bool bracketedPaste;
  final int stdoutByteCount;
  final int stderrByteCount;

  bool get succeeded => exitCode == 0;
}

final class TmuxPasteExecutionException implements Exception {
  const TmuxPasteExecutionException({required this.kind, this.exitCode});

  final TmuxPasteFailureKind kind;
  final int? exitCode;

  @override
  String toString() {
    final int? code = exitCode;
    if (code == null) {
      return 'Tmux paste failed: ${kind.name}';
    }

    return 'Tmux paste failed: ${kind.name} (exitCode: $code)';
  }
}

final class TmuxPasteSshExecutor {
  const TmuxPasteSshExecutor({
    required SshExecClient client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client;

  final SshExecClient _client;
  final Duration timeout;

  Future<TmuxPasteExecutionResult> execute(
    TmuxPasteRequest request, {
    TmuxInputOperationGuard? operationGuard,
  }) async {
    final TmuxInputOperationGuard? guard = operationGuard;
    _throwIfInactive(guard);
    final SshExecChannel channel;

    try {
      channel = await _client.execute(request.command);
    } on Object {
      throw const TmuxPasteExecutionException(
        kind: TmuxPasteFailureKind.executeFailed,
      );
    }

    await _cancelIfInactive(channel, guard);

    try {
      await _cancelIfInactive(channel, guard);
      await channel.writeStdin(request.stdinBytes);
      await _cancelIfInactive(channel, guard);
    } on TmuxInputOperationCancelled {
      rethrow;
    } on Object {
      await _cancelQuietly(channel);
      throw const TmuxPasteExecutionException(
        kind: TmuxPasteFailureKind.stdinWriteFailed,
      );
    }

    try {
      await _cancelIfInactive(channel, guard);
      await channel.closeStdin();
      await _cancelIfInactive(channel, guard);
    } on TmuxInputOperationCancelled {
      rethrow;
    } on Object {
      await _cancelQuietly(channel);
      throw const TmuxPasteExecutionException(
        kind: TmuxPasteFailureKind.stdinCloseFailed,
      );
    }

    final SshExecResult result;

    try {
      await _cancelIfInactive(channel, guard);
      result = await channel.wait(timeout: timeout).timeout(timeout);
      await _cancelIfInactive(channel, guard);
    } on TmuxInputOperationCancelled {
      rethrow;
    } on TimeoutException {
      await _cancelQuietly(channel);
      throw const TmuxPasteExecutionException(
        kind: TmuxPasteFailureKind.timeout,
      );
    } on Object {
      await _cancelQuietly(channel);
      throw const TmuxPasteExecutionException(
        kind: TmuxPasteFailureKind.waitFailed,
      );
    }

    if (!result.succeeded) {
      throw TmuxPasteExecutionException(
        kind: TmuxPasteFailureKind.nonZeroExit,
        exitCode: result.exitCode,
      );
    }

    return TmuxPasteExecutionResult(
      exitCode: result.exitCode,
      pastedByteCount: request.stdinBytes.length,
      bracketedPaste: request.bracketedPaste,
      stdoutByteCount: result.stdoutByteCount,
      stderrByteCount: result.stderrByteCount,
    );
  }

  static Future<void> _cancelQuietly(SshExecChannel channel) async {
    try {
      await channel.cancel();
    } on Object {
      return;
    }
  }

  static void _throwIfInactive(TmuxInputOperationGuard? guard) {
    if (guard == null || guard.isActive) {
      return;
    }

    throw const TmuxInputOperationCancelled();
  }

  static Future<void> _cancelIfInactive(
    SshExecChannel channel,
    TmuxInputOperationGuard? guard,
  ) async {
    if (guard == null || guard.isActive) {
      return;
    }

    await _cancelQuietly(channel);
    throw const TmuxInputOperationCancelled();
  }
}
