import 'dart:async';

import '../ssh/ssh_exec_client.dart';
import 'tmux_commands.dart';
import 'tmux_key_input.dart';
import 'tmux_paste_ssh_executor.dart';

enum TmuxKeySendFailureKind {
  executeFailed,
  stdinCloseFailed,
  timeout,
  waitFailed,
  nonZeroExit,
}

final class TmuxKeySendResult {
  const TmuxKeySendResult({
    required this.exitCode,
    required this.stdoutByteCount,
    required this.stderrByteCount,
  }) : assert(stdoutByteCount >= 0),
       assert(stderrByteCount >= 0);

  final int? exitCode;
  final int stdoutByteCount;
  final int stderrByteCount;

  bool get succeeded => exitCode == 0;
}

final class TmuxKeySendException implements Exception {
  const TmuxKeySendException({required this.kind, this.exitCode});

  final TmuxKeySendFailureKind kind;
  final int? exitCode;

  @override
  String toString() {
    final int? code = exitCode;
    if (code == null) {
      return 'Tmux key send failed: ${kind.name}';
    }

    return 'Tmux key send failed: ${kind.name} (exitCode: $code)';
  }
}

final class TmuxKeySender {
  const TmuxKeySender({
    required SshExecClient client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client;

  final SshExecClient _client;
  final Duration timeout;

  Future<TmuxKeySendResult> sendKeyChord(
    String paneId,
    TmuxKeyChord chord, {
    TmuxInputOperationGuard? operationGuard,
  }) {
    return _sendCommand(
      TmuxCommands.sendKeys(paneId, chord.toTmuxKeyName()),
      operationGuard,
    );
  }

  // Sends a pre-formatted tmux key name (e.g. `C-c`, `S-Enter`, `BTab`, `M-a`)
  // straight through `send-keys` with no `-l`, so tmux interprets it as a named
  // key rather than literal text. The name is passed to the command builder
  // unchanged and never surfaced in exceptions.
  Future<void> sendRawKeyName(
    String paneId,
    String tmuxKeyName, {
    TmuxInputOperationGuard? operationGuard,
  }) async {
    await _sendCommand(
      TmuxCommands.sendKeys(paneId, tmuxKeyName),
      operationGuard,
    );
  }

  Future<TmuxKeySendResult> _sendCommand(
    String command,
    TmuxInputOperationGuard? operationGuard,
  ) async {
    _throwIfInactive(operationGuard);
    final Future<SshExecChannel> channelFuture = _client.execute(command);
    final SshExecChannel channel;

    try {
      channel = await channelFuture.timeout(timeout);
    } on TimeoutException {
      _cancelLateChannel(channelFuture);
      throw const TmuxKeySendException(kind: TmuxKeySendFailureKind.timeout);
    } on Object {
      throw const TmuxKeySendException(
        kind: TmuxKeySendFailureKind.executeFailed,
      );
    }

    await _cancelIfInactive(channel, operationGuard);

    try {
      await _cancelIfInactive(channel, operationGuard);
      await channel.closeStdin();
      await _cancelIfInactive(channel, operationGuard);
    } on TmuxInputOperationCancelled {
      rethrow;
    } on Object {
      await _cancelQuietly(channel);
      throw const TmuxKeySendException(
        kind: TmuxKeySendFailureKind.stdinCloseFailed,
      );
    }

    final SshExecResult result;

    try {
      await _cancelIfInactive(channel, operationGuard);
      result = await channel.wait(timeout: timeout).timeout(timeout);
      await _cancelIfInactive(channel, operationGuard);
    } on TmuxInputOperationCancelled {
      rethrow;
    } on TimeoutException {
      await _cancelQuietly(channel);
      throw const TmuxKeySendException(kind: TmuxKeySendFailureKind.timeout);
    } on Object {
      await _cancelQuietly(channel);
      throw const TmuxKeySendException(kind: TmuxKeySendFailureKind.waitFailed);
    }

    if (!result.succeeded) {
      throw TmuxKeySendException(
        kind: TmuxKeySendFailureKind.nonZeroExit,
        exitCode: result.exitCode,
      );
    }

    return TmuxKeySendResult(
      exitCode: result.exitCode,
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

  static void _cancelLateChannel(Future<SshExecChannel> channelFuture) {
    unawaited(
      channelFuture
          .then<void>((SshExecChannel channel) async {
            await _cancelQuietly(channel);
          })
          .catchError((Object error, StackTrace stackTrace) {}),
    );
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
