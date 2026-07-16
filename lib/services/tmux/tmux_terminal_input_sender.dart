import 'dart:async';
import 'dart:convert';

import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';

import 'tmux_commands.dart';
import 'tmux_paste_ssh_executor.dart';

enum TmuxTerminalInputFailureKind {
  executeFailed,
  stdinWriteFailed,
  stdinCloseFailed,
  timeout,
  waitFailed,
  nonZeroExit,
  emptyPayload,
}

final class TmuxTerminalInputResult {
  const TmuxTerminalInputResult({
    required this.exitCode,
    required this.inputByteCount,
    required this.mode,
    required this.stdoutByteCount,
    required this.stderrByteCount,
  }) : assert(inputByteCount >= 0),
       assert(stdoutByteCount >= 0),
       assert(stderrByteCount >= 0);

  final int? exitCode;
  final int inputByteCount;
  final TerminalInputMode mode;
  final int stdoutByteCount;
  final int stderrByteCount;

  bool get succeeded => exitCode == 0;
}

final class TmuxTerminalInputException implements Exception {
  const TmuxTerminalInputException({required this.kind, this.exitCode});

  final TmuxTerminalInputFailureKind kind;
  final int? exitCode;

  @override
  String toString() {
    final int? code = exitCode;
    if (code == null) {
      return 'Tmux terminal input failed: ${kind.name}';
    }

    return 'Tmux terminal input failed: ${kind.name} (exitCode: $code)';
  }
}

final class TmuxTerminalInputSender {
  const TmuxTerminalInputSender({
    required SshExecClient client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client;

  final SshExecClient _client;
  final Duration timeout;

  Future<TmuxTerminalInputResult> sendText(
    String paneId,
    String text,
    TerminalInputMode mode, {
    TmuxInputOperationGuard? operationGuard,
  }) async {
    if (text.isEmpty) {
      throw const TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.emptyPayload,
      );
    }

    return await switch (mode) {
      TerminalInputMode.directKey => _sendDirect(paneId, text, operationGuard),
      TerminalInputMode.protected => _sendProtected(
        paneId,
        text,
        operationGuard,
      ),
    };
  }

  Future<TmuxTerminalInputResult> _sendDirect(
    String paneId,
    String text,
    TmuxInputOperationGuard? operationGuard,
  ) async {
    _throwIfInactive(operationGuard);
    final Future<SshExecChannel> channelFuture = _client.execute(
      TmuxCommands.sendKeys(paneId, text, literal: true),
    );
    final SshExecChannel channel;

    try {
      channel = await channelFuture.timeout(timeout);
    } on TimeoutException {
      _cancelLateChannel(channelFuture);
      throw const TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.timeout,
      );
    } on Object {
      throw const TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.executeFailed,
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
      throw const TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.stdinCloseFailed,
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
      throw const TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.timeout,
      );
    } on Object {
      await _cancelQuietly(channel);
      throw const TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.waitFailed,
      );
    }

    if (!result.succeeded) {
      throw TmuxTerminalInputException(
        kind: TmuxTerminalInputFailureKind.nonZeroExit,
        exitCode: result.exitCode,
      );
    }

    return TmuxTerminalInputResult(
      exitCode: result.exitCode,
      inputByteCount: utf8.encode(text).length,
      mode: TerminalInputMode.directKey,
      stdoutByteCount: result.stdoutByteCount,
      stderrByteCount: result.stderrByteCount,
    );
  }

  Future<TmuxTerminalInputResult> _sendProtected(
    String paneId,
    String text,
    TmuxInputOperationGuard? operationGuard,
  ) async {
    final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
      paneId,
      text,
      bracketedPaste: false,
    );
    final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
      client: _client,
      timeout: timeout,
    );

    try {
      final TmuxPasteExecutionResult result = await executor.execute(
        request,
        operationGuard: operationGuard,
      );
      return TmuxTerminalInputResult(
        exitCode: result.exitCode,
        inputByteCount: result.pastedByteCount,
        mode: TerminalInputMode.protected,
        stdoutByteCount: result.stdoutByteCount,
        stderrByteCount: result.stderrByteCount,
      );
    } on TmuxInputOperationCancelled {
      rethrow;
    } on TmuxPasteExecutionException catch (error) {
      throw TmuxTerminalInputException(
        kind: _failureKindFromPaste(error.kind),
        exitCode: error.exitCode,
      );
    }
  }

  static TmuxTerminalInputFailureKind _failureKindFromPaste(
    TmuxPasteFailureKind kind,
  ) {
    return switch (kind) {
      TmuxPasteFailureKind.executeFailed =>
        TmuxTerminalInputFailureKind.executeFailed,
      TmuxPasteFailureKind.stdinWriteFailed =>
        TmuxTerminalInputFailureKind.stdinWriteFailed,
      TmuxPasteFailureKind.stdinCloseFailed =>
        TmuxTerminalInputFailureKind.stdinCloseFailed,
      TmuxPasteFailureKind.timeout => TmuxTerminalInputFailureKind.timeout,
      TmuxPasteFailureKind.waitFailed =>
        TmuxTerminalInputFailureKind.waitFailed,
      TmuxPasteFailureKind.nonZeroExit =>
        TmuxTerminalInputFailureKind.nonZeroExit,
    };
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
