import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_paste_ssh_executor.dart';
import 'package:telemux/services/tmux/tmux_terminal_input_sender.dart';

void main() {
  group('TmuxTerminalInputSender', () {
    test(
      'direct mode executes literal send-keys without stdin payload',
      () async {
        const String payload = "echo 'safe'";
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          result: const SshExecResult(
            exitCode: 0,
            stdoutByteCount: 3,
            stderrByteCount: 4,
          ),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxTerminalInputSender sender = TmuxTerminalInputSender(
          client: client,
          timeout: const Duration(seconds: 7),
        );

        final TmuxTerminalInputResult result = await sender.sendText(
          '%1',
          payload,
          TerminalInputMode.directKey,
        );

        expect(
          client.executedCommand,
          TmuxCommands.sendKeys('%1', payload, literal: true),
        );
        expect(client.executedCommand, contains(' -l '));
        expect(channel.writtenBytes, isEmpty);
        expect(channel.stdinClosed, isTrue);
        expect(channel.waitTimeout, const Duration(seconds: 7));
        expect(result.succeeded, isTrue);
        expect(result.mode, TerminalInputMode.directKey);
        expect(result.inputByteCount, utf8.encode(payload).length);
        expect(result.stdoutByteCount, 3);
        expect(result.stderrByteCount, 4);
      },
    );

    test('protected mode writes UTF-8 through stdin only', () async {
      const String payload = "secret \$(whoami)\nпривет\n日本語";
      final String encoded = base64.encode(utf8.encode(payload));
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxTerminalInputSender sender = TmuxTerminalInputSender(
        client: client,
      );

      final TmuxTerminalInputResult result = await sender.sendText(
        '%1',
        payload,
        TerminalInputMode.protected,
      );

      expect(client.executedCommand, contains('tmux load-buffer'));
      expect(client.executedCommand, contains('tmux paste-buffer -d -b'));
      expect(client.executedCommand, isNot(contains('paste-buffer -d -p -b')));
      expect(client.executedCommand, isNot(contains(payload)));
      expect(client.executedCommand, isNot(contains(encoded)));
      expect(client.executedCommand, isNot(contains('encoded=')));
      expect(client.executedCommand, isNot(contains('base64 -d')));
      expect(client.executedCommand, isNot(contains('base64 -D')));
      expect(client.executedCommand, isNot(contains('send-keys -l')));
      expect(client.executedCommand, isNot(contains('whoami')));
      expect(client.executedCommand, isNot(contains('привет')));
      expect(channel.writtenBytes, utf8.encode(payload));
      expect(channel.stdinClosed, isTrue);
      expect(result.succeeded, isTrue);
      expect(result.mode, TerminalInputMode.protected);
      expect(result.inputByteCount, utf8.encode(payload).length);
    });

    test('empty payload fails without SSH execution', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        channel: _FakeSshExecChannel(),
      );
      final TmuxTerminalInputSender sender = TmuxTerminalInputSender(
        client: client,
      );

      final TmuxTerminalInputException error = await _captureFailure(
        sender.sendText('%1', '', TerminalInputMode.directKey),
      );

      expect(error.kind, TmuxTerminalInputFailureKind.emptyPayload);
      expect(client.executedCommand, isNull);
    });

    test('non-zero exit is sanitized', () async {
      const String payload = 'secret token from /home/me';
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        result: const SshExecResult(
          exitCode: 2,
          stdoutByteCount: 9,
          stderrByteCount: 11,
        ),
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxTerminalInputSender sender = TmuxTerminalInputSender(
        client: client,
      );

      final TmuxTerminalInputException error = await _captureFailure(
        sender.sendText('%secret-pane', payload, TerminalInputMode.directKey),
      );

      expect(error.kind, TmuxTerminalInputFailureKind.nonZeroExit);
      expect(error.exitCode, 2);
      _expectSafeException(error, payload);
    });

    test(
      'protected write failure maps to sanitized terminal input failure',
      () async {
        const String payload = 'secret payload';
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          writeFailure: Exception('write leaked $payload'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxTerminalInputSender sender = TmuxTerminalInputSender(
          client: client,
        );

        final TmuxTerminalInputException error = await _captureFailure(
          sender.sendText('%1', payload, TerminalInputMode.protected),
        );

        expect(error.kind, TmuxTerminalInputFailureKind.stdinWriteFailed);
        expect(channel.cancelCount, 1);
        _expectSafeException(error, payload);
      },
    );

    test('timeout is sanitized and cancels channel', () async {
      const String payload = 'secret payload';
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        neverCompletingWait: true,
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxTerminalInputSender sender = TmuxTerminalInputSender(
        client: client,
        timeout: const Duration(milliseconds: 1),
      );

      final TmuxTerminalInputException error = await _captureFailure(
        sender.sendText('%1', payload, TerminalInputMode.directKey),
      );

      expect(error.kind, TmuxTerminalInputFailureKind.timeout);
      expect(channel.cancelCount, 1);
      _expectSafeException(error, payload);
    });

    test('cancels a late direct-text channel before stdin close', () async {
      int currentGeneration = 0;
      final Completer<SshExecChannel> lateChannel = Completer<SshExecChannel>();
      final _FakeSshExecChannel staleChannel = _FakeSshExecChannel();
      final TmuxTerminalInputSender staleSender = TmuxTerminalInputSender(
        client: _FakeSshExecClient(
          channel: staleChannel,
          executeFuture: lateChannel.future,
        ),
      );
      final _GenerationOperationGuard staleGuard = _GenerationOperationGuard(
        operationGeneration: currentGeneration,
        currentGeneration: () => currentGeneration,
      );

      final Future<TmuxTerminalInputResult> staleOperation = staleSender
          .sendText(
            '%1',
            'G0 direct text',
            TerminalInputMode.directKey,
            operationGuard: staleGuard,
          );
      await pumpEventQueue();

      currentGeneration = 1;
      lateChannel.complete(staleChannel);

      await expectLater(
        staleOperation,
        throwsA(isA<TmuxInputOperationCancelled>()),
      );
      expect(staleChannel.stdinClosed, isFalse);
      expect(staleChannel.writtenBytes, isEmpty);
      expect(staleChannel.cancelCount, 1);

      final _FakeSshExecChannel freshChannel = _FakeSshExecChannel();
      final TmuxTerminalInputSender freshSender = TmuxTerminalInputSender(
        client: _FakeSshExecClient(channel: freshChannel),
      );
      final _GenerationOperationGuard freshGuard = _GenerationOperationGuard(
        operationGeneration: currentGeneration,
        currentGeneration: () => currentGeneration,
      );

      await freshSender.sendText(
        '%1',
        'G1 direct text',
        TerminalInputMode.directKey,
        operationGuard: freshGuard,
      );
      expect(freshChannel.stdinClosed, isTrue);
      expect(freshChannel.cancelCount, 0);
    });
  });
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({required this.channel, this.executeFuture});

  final _FakeSshExecChannel channel;
  final Future<SshExecChannel>? executeFuture;
  String? executedCommand;

  @override
  Future<SshExecChannel> execute(String command) async {
    executedCommand = command;
    final Future<SshExecChannel>? pending = executeFuture;
    if (pending != null) {
      return pending;
    }
    return channel;
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    throw UnimplementedError();
  }
}

final class _GenerationOperationGuard implements TmuxInputOperationGuard {
  const _GenerationOperationGuard({
    required this.operationGeneration,
    required this.currentGeneration,
  });

  final int operationGeneration;
  final int Function() currentGeneration;

  @override
  bool get isActive => operationGeneration == currentGeneration();
}

final class _FakeSshExecChannel implements SshExecChannel {
  _FakeSshExecChannel({
    this.result = const SshExecResult(
      exitCode: 0,
      stdoutByteCount: 0,
      stderrByteCount: 0,
    ),
    this.writeFailure,
    this.neverCompletingWait = false,
  });

  final SshExecResult result;
  final Object? writeFailure;
  final bool neverCompletingWait;
  bool stdinClosed = false;
  Duration? waitTimeout;
  int cancelCount = 0;
  List<int> writtenBytes = <int>[];

  @override
  Future<void> writeStdin(List<int> bytes) async {
    final Object? failure = writeFailure;
    if (failure != null) {
      throw failure;
    }

    writtenBytes = List<int>.unmodifiable(bytes);
  }

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
  }

  @override
  Future<SshExecResult> wait({required Duration timeout}) {
    waitTimeout = timeout;
    if (neverCompletingWait) {
      return Completer<SshExecResult>().future;
    }

    return Future<SshExecResult>.value(result);
  }

  @override
  Future<void> cancel() async {
    cancelCount += 1;
  }
}

Future<TmuxTerminalInputException> _captureFailure(
  Future<Object?> future,
) async {
  try {
    await future;
  } on TmuxTerminalInputException catch (error) {
    return error;
  }

  fail('expected TmuxTerminalInputException');
}

void _expectSafeException(TmuxTerminalInputException error, String payload) {
  final String message = error.toString();

  expect(message, isNot(contains(payload)));
  expect(message, isNot(contains(base64.encode(utf8.encode(payload)))));
  expect(message, isNot(contains('%secret-pane')));
  expect(message, isNot(contains('/home/me')));
  expect(message, isNot(contains('token')));
  expect(message, isNot(contains('stderr')));
  expect(message, isNot(contains('stdout')));
}
