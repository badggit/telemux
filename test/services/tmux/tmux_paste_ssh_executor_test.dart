import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_paste_ssh_executor.dart';

void main() {
  group('TmuxPasteSshExecutor', () {
    test(
      'executes paste request with stdin write close wait ordering',
      () async {
        final String payload = _sensitivePayload();
        final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
          '%1',
          payload,
        );
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          result: const SshExecResult(
            exitCode: 0,
            stdoutByteCount: 3,
            stderrByteCount: 4,
          ),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
          client: client,
          timeout: const Duration(seconds: 7),
        );

        final TmuxPasteExecutionResult result = await executor.execute(request);

        expect(client.executedCommand, request.command);
        expect(client.executedCommand, isNot(contains(payload)));
        expect(
          client.executedCommand,
          isNot(contains(base64.encode(utf8.encode(payload)))),
        );
        expect(channel.writtenBytes, request.stdinBytes);
        expect(channel.waitTimeout, const Duration(seconds: 7));
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.writeStdin,
          _FakeEvent.closeStdin,
          _FakeEvent.wait,
        ]);
        expect(result.exitCode, 0);
        expect(result.pastedByteCount, request.stdinBytes.length);
        expect(result.bracketedPaste, isTrue);
        expect(result.stdoutByteCount, 3);
        expect(result.stderrByteCount, 4);
        expect(result.succeeded, isTrue);
      },
    );

    test('supports empty payloads and still closes stdin', () async {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        '',
        bracketedPaste: false,
      );
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
        client: client,
      );

      final TmuxPasteExecutionResult result = await executor.execute(request);

      expect(channel.writtenBytes, isEmpty);
      expect(channel.events, <_FakeEvent>[
        _FakeEvent.execute,
        _FakeEvent.writeStdin,
        _FakeEvent.closeStdin,
        _FakeEvent.wait,
      ]);
      expect(result.pastedByteCount, 0);
      expect(result.bracketedPaste, isFalse);
    });

    test('non-zero exit throws sanitized exception', () async {
      final String payload = _sensitivePayload();
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%secret-target',
        payload,
      );
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        result: const SshExecResult(
          exitCode: 2,
          stdoutByteCount: 99,
          stderrByteCount: 101,
        ),
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
        client: client,
      );

      final TmuxPasteExecutionException error = await _capturePasteFailure(
        executor.execute(request),
      );

      expect(error.kind, TmuxPasteFailureKind.nonZeroExit);
      expect(error.exitCode, 2);
      _expectSafeException(error, payload, request);
      expect(channel.cancelCount, 0);
    });

    test('trap-guarded paste command still surfaces a failed paste', () async {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        _sensitivePayload(),
      );
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        result: const SshExecResult(
          exitCode: 1,
          stdoutByteCount: 0,
          stderrByteCount: 12,
        ),
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
        client: client,
      );

      // The cleanup trap must not mask the paste exit status: a paste into a
      // dead pane exits 1 and the caller has to see it.
      expect(request.command, contains("trap 'tmux delete-buffer"));

      final TmuxPasteExecutionException error = await _capturePasteFailure(
        executor.execute(request),
      );

      expect(error.kind, TmuxPasteFailureKind.nonZeroExit);
      expect(error.exitCode, 1);
    });

    test('execute failure is sanitized without channel cancellation', () async {
      final String payload = _sensitivePayload();
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        payload,
      );
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(
        channel: channel,
        executeFailure: Exception('execute leaked $payload'),
      );
      final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
        client: client,
      );

      final TmuxPasteExecutionException error = await _capturePasteFailure(
        executor.execute(request),
      );

      expect(error.kind, TmuxPasteFailureKind.executeFailed);
      _expectSafeException(error, payload, request);
      expect(channel.cancelCount, 0);
      expect(channel.events, <_FakeEvent>[_FakeEvent.execute]);
    });

    test(
      'write failure cancels channel and throws sanitized exception',
      () async {
        final String payload = _sensitivePayload();
        final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
          '%1',
          payload,
        );
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          writeFailure: Exception('write leaked $payload'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
          client: client,
        );

        final TmuxPasteExecutionException error = await _capturePasteFailure(
          executor.execute(request),
        );

        expect(error.kind, TmuxPasteFailureKind.stdinWriteFailed);
        _expectSafeException(error, payload, request);
        expect(channel.cancelCount, 1);
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.writeStdin,
          _FakeEvent.cancel,
        ]);
      },
    );

    test(
      'close failure cancels channel and throws sanitized exception',
      () async {
        final String payload = _sensitivePayload();
        final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
          '%1',
          payload,
        );
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          closeFailure: Exception('close leaked $payload'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
          client: client,
        );

        final TmuxPasteExecutionException error = await _capturePasteFailure(
          executor.execute(request),
        );

        expect(error.kind, TmuxPasteFailureKind.stdinCloseFailed);
        _expectSafeException(error, payload, request);
        expect(channel.cancelCount, 1);
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.writeStdin,
          _FakeEvent.closeStdin,
          _FakeEvent.cancel,
        ]);
      },
    );

    test(
      'wait timeout cancels channel and throws sanitized exception',
      () async {
        final String payload = _sensitivePayload();
        final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
          '%1',
          payload,
        );
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          waitFailure: TimeoutException('wait leaked $payload'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
          client: client,
        );

        final TmuxPasteExecutionException error = await _capturePasteFailure(
          executor.execute(request),
        );

        expect(error.kind, TmuxPasteFailureKind.timeout);
        _expectSafeException(error, payload, request);
        expect(channel.cancelCount, 1);
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.writeStdin,
          _FakeEvent.closeStdin,
          _FakeEvent.wait,
          _FakeEvent.cancel,
        ]);
      },
    );

    test('never-completing wait is boundary timed out and canceled', () async {
      final String payload = _sensitivePayload();
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        payload,
      );
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        neverCompletingWait: true,
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
        client: client,
        timeout: const Duration(milliseconds: 1),
      );

      final TmuxPasteExecutionException error = await _capturePasteFailure(
        executor.execute(request),
      );

      expect(error.kind, TmuxPasteFailureKind.timeout);
      _expectSafeException(error, payload, request);
      expect(channel.waitTimeout, const Duration(milliseconds: 1));
      expect(channel.cancelCount, 1);
      expect(channel.events, <_FakeEvent>[
        _FakeEvent.execute,
        _FakeEvent.writeStdin,
        _FakeEvent.closeStdin,
        _FakeEvent.wait,
        _FakeEvent.cancel,
      ]);
    });

    test(
      'wait failure cancels channel and throws sanitized exception',
      () async {
        final String payload = _sensitivePayload();
        final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
          '%1',
          payload,
        );
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          waitFailure: Exception('wait leaked $payload'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxPasteSshExecutor executor = TmuxPasteSshExecutor(
          client: client,
        );

        final TmuxPasteExecutionException error = await _capturePasteFailure(
          executor.execute(request),
        );

        expect(error.kind, TmuxPasteFailureKind.waitFailed);
        _expectSafeException(error, payload, request);
        expect(channel.cancelCount, 1);
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.writeStdin,
          _FakeEvent.closeStdin,
          _FakeEvent.wait,
          _FakeEvent.cancel,
        ]);
      },
    );

    test(
      'cancels a late protected-paste channel from an invalidated operation',
      () async {
        int currentGeneration = 0;
        final Completer<SshExecChannel> lateChannel =
            Completer<SshExecChannel>();
        final _FakeSshExecChannel staleChannel = _FakeSshExecChannel();
        final _FakeSshExecClient staleClient = _FakeSshExecClient(
          channel: staleChannel,
          executeFuture: lateChannel.future,
        );
        final TmuxPasteSshExecutor staleExecutor = TmuxPasteSshExecutor(
          client: staleClient,
        );
        final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
          '%1',
          'protected G0 text',
        );
        final _GenerationOperationGuard staleGuard = _GenerationOperationGuard(
          operationGeneration: currentGeneration,
          currentGeneration: () => currentGeneration,
        );

        final Future<TmuxPasteExecutionResult> staleOperation = staleExecutor
            .execute(request, operationGuard: staleGuard);
        await pumpEventQueue();

        // Unlocking G1 never reactivates the guard captured by G0.
        currentGeneration = 1;
        lateChannel.complete(staleChannel);

        await expectLater(
          staleOperation,
          throwsA(isA<TmuxInputOperationCancelled>()),
        );
        expect(staleChannel.writtenBytes, isEmpty);
        expect(staleChannel.cancelCount, 1);
        expect(staleChannel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.cancel,
        ]);

        final _FakeSshExecChannel freshChannel = _FakeSshExecChannel();
        final TmuxPasteSshExecutor freshExecutor = TmuxPasteSshExecutor(
          client: _FakeSshExecClient(channel: freshChannel),
        );
        final _GenerationOperationGuard freshGuard = _GenerationOperationGuard(
          operationGeneration: currentGeneration,
          currentGeneration: () => currentGeneration,
        );

        await freshExecutor.execute(request, operationGuard: freshGuard);
        expect(freshChannel.writtenBytes, request.stdinBytes);
        expect(freshChannel.stdinClosed, isTrue);
        expect(freshChannel.cancelCount, 0);
      },
    );
  });
}

enum _FakeEvent { execute, writeStdin, closeStdin, wait, cancel }

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({
    required this.channel,
    this.executeFailure,
    this.executeFuture,
  });

  final _FakeSshExecChannel channel;
  final Exception? executeFailure;
  final Future<SshExecChannel>? executeFuture;
  String? executedCommand;

  @override
  Future<SshExecChannel> execute(String command) async {
    channel.events.add(_FakeEvent.execute);
    executedCommand = command;

    final Exception? failure = executeFailure;
    if (failure != null) {
      throw failure;
    }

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

final class _FakeSshExecChannel implements SshExecChannel {
  _FakeSshExecChannel({
    this.writeFailure,
    this.closeFailure,
    this.waitFailure,
    this.neverCompletingWait = false,
    this.result = const SshExecResult(
      exitCode: 0,
      stdoutByteCount: 0,
      stderrByteCount: 0,
    ),
  });

  final Exception? writeFailure;
  final Exception? closeFailure;
  final Exception? waitFailure;
  final bool neverCompletingWait;
  final SshExecResult result;
  final List<_FakeEvent> events = <_FakeEvent>[];
  List<int> writtenBytes = <int>[];
  bool stdinClosed = false;
  Duration? waitTimeout;
  int cancelCount = 0;

  @override
  Future<void> writeStdin(List<int> bytes) async {
    events.add(_FakeEvent.writeStdin);
    writtenBytes = List<int>.unmodifiable(bytes);

    final Exception? failure = writeFailure;
    if (failure != null) {
      throw failure;
    }
  }

  @override
  Future<void> closeStdin() async {
    events.add(_FakeEvent.closeStdin);
    stdinClosed = true;

    final Exception? failure = closeFailure;
    if (failure != null) {
      throw failure;
    }
  }

  @override
  Future<SshExecResult> wait({required Duration timeout}) async {
    events.add(_FakeEvent.wait);
    waitTimeout = timeout;

    final Exception? failure = waitFailure;
    if (failure != null) {
      throw failure;
    }

    if (neverCompletingWait) {
      return Completer<SshExecResult>().future;
    }

    return result;
  }

  @override
  Future<void> cancel() async {
    events.add(_FakeEvent.cancel);
    cancelCount += 1;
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

String _sensitivePayload() {
  return "echo 'safe'; rm -rf \$HOME\n"
      'first line\n'
      'second line\n'
      'привет\n'
      '日本語';
}

Future<TmuxPasteExecutionException> _capturePasteFailure(
  Future<TmuxPasteExecutionResult> future,
) async {
  try {
    await future;
  } on TmuxPasteExecutionException catch (error) {
    return error;
  }

  fail('Expected TmuxPasteExecutionException');
}

void _expectSafeException(
  TmuxPasteExecutionException error,
  String payload,
  TmuxPasteRequest request,
) {
  final String message = error.toString();

  expect(message, isNot(contains(payload)));
  expect(message, isNot(contains(base64.encode(utf8.encode(payload)))));
  expect(message, isNot(contains(request.command)));
  expect(message, isNot(contains(request.target)));
  expect(message, isNot(contains(request.bufferName)));
  expect(message, isNot(contains('stdout')));
  expect(message, isNot(contains('stderr')));
  expect(message, isNot(contains('leaked')));
}
