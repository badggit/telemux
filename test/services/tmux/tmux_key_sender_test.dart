import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_key_input.dart';
import 'package:telemux/services/tmux/tmux_key_sender.dart';
import 'package:telemux/services/tmux/tmux_paste_ssh_executor.dart';

void main() {
  group('TmuxKeySender', () {
    test('executes key command with close wait ordering', () async {
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        result: const SshExecResult(
          exitCode: 0,
          stdoutByteCount: 7,
          stderrByteCount: 9,
        ),
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxKeySender sender = TmuxKeySender(
        client: client,
        timeout: const Duration(seconds: 4),
      );

      final TmuxKeySendResult result = await sender.sendKeyChord(
        '%1',
        TmuxKeyChord.special(TmuxSpecialKey.enter),
      );

      expect(client.executedCommand, TmuxCommands.sendKeys('%1', 'Enter'));
      expect(channel.waitTimeout, const Duration(seconds: 4));
      expect(channel.events, <_FakeEvent>[
        _FakeEvent.execute,
        _FakeEvent.closeStdin,
        _FakeEvent.wait,
      ]);
      expect(channel.writtenBytes, isEmpty);
      expect(result.exitCode, 0);
      expect(result.stdoutByteCount, 7);
      expect(result.stderrByteCount, 9);
      expect(result.succeeded, isTrue);
    });

    test('throws sanitized exception on non-zero exit', () async {
      const String paneId = '%secret-pane';
      const String sensitiveText = 'super secret terminal input';
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        result: const SshExecResult(
          exitCode: 2,
          stdoutByteCount: 17,
          stderrByteCount: 19,
        ),
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxKeySender sender = TmuxKeySender(client: client);

      final TmuxKeySendException error = await _captureKeySendFailure(
        sender.sendKeyChord(paneId, TmuxKeyChord.special(TmuxSpecialKey.enter)),
      );

      expect(error.kind, TmuxKeySendFailureKind.nonZeroExit);
      expect(error.exitCode, 2);
      _expectSafeException(
        error,
        sensitiveText,
        paneId,
        client.executedCommand,
      );
      _expectCommandDoesNotContainSensitiveText(
        client.executedCommand,
        sensitiveText,
      );
      expect(channel.cancelCount, 0);
    });

    test('execute failure is sanitized without channel cancellation', () async {
      const String paneId = '%secret-pane';
      const String sensitiveText = 'terminal input leaked by execute cause';
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(
        channel: channel,
        executeFailure: Exception('execute leaked $sensitiveText'),
      );
      final TmuxKeySender sender = TmuxKeySender(client: client);

      final TmuxKeySendException error = await _captureKeySendFailure(
        sender.sendKeyChord(
          paneId,
          TmuxKeyChord.special(TmuxSpecialKey.escape),
        ),
      );

      expect(error.kind, TmuxKeySendFailureKind.executeFailed);
      _expectSafeException(
        error,
        sensitiveText,
        paneId,
        client.executedCommand,
      );
      _expectCommandDoesNotContainSensitiveText(
        client.executedCommand,
        sensitiveText,
      );
      expect(channel.cancelCount, 0);
      expect(channel.events, <_FakeEvent>[_FakeEvent.execute]);
    });

    test(
      'close failure cancels channel and throws sanitized exception',
      () async {
        const String paneId = '%secret-pane';
        const String sensitiveText = 'terminal input leaked by close cause';
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          closeFailure: Exception('close leaked $sensitiveText'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxKeySender sender = TmuxKeySender(client: client);

        final TmuxKeySendException error = await _captureKeySendFailure(
          sender.sendKeyChord(paneId, TmuxKeyChord.special(TmuxSpecialKey.tab)),
        );

        expect(error.kind, TmuxKeySendFailureKind.stdinCloseFailed);
        _expectSafeException(
          error,
          sensitiveText,
          paneId,
          client.executedCommand,
        );
        _expectCommandDoesNotContainSensitiveText(
          client.executedCommand,
          sensitiveText,
        );
        expect(channel.cancelCount, 1);
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.closeStdin,
          _FakeEvent.cancel,
        ]);
      },
    );

    test(
      'wait failure cancels channel and throws sanitized exception',
      () async {
        const String paneId = '%secret-pane';
        const String sensitiveText = 'terminal input leaked by wait cause';
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          waitFailure: Exception('wait leaked $sensitiveText'),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxKeySender sender = TmuxKeySender(client: client);

        final TmuxKeySendException error = await _captureKeySendFailure(
          sender.sendKeyChord(
            paneId,
            TmuxKeyChord.special(TmuxSpecialKey.left),
          ),
        );

        expect(error.kind, TmuxKeySendFailureKind.waitFailed);
        _expectSafeException(
          error,
          sensitiveText,
          paneId,
          client.executedCommand,
        );
        _expectCommandDoesNotContainSensitiveText(
          client.executedCommand,
          sensitiveText,
        );
        expect(channel.cancelCount, 1);
        expect(channel.events, <_FakeEvent>[
          _FakeEvent.execute,
          _FakeEvent.closeStdin,
          _FakeEvent.wait,
          _FakeEvent.cancel,
        ]);
      },
    );

    test('never-completing wait is boundary timed out and canceled', () async {
      const String paneId = '%secret-pane';
      const String sensitiveText = 'terminal input leaked by timeout cause';
      final _FakeSshExecChannel channel = _FakeSshExecChannel(
        neverCompletingWait: true,
      );
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxKeySender sender = TmuxKeySender(
        client: client,
        timeout: const Duration(milliseconds: 1),
      );

      final TmuxKeySendException error = await _captureKeySendFailure(
        sender.sendKeyChord(paneId, TmuxKeyChord.special(TmuxSpecialKey.right)),
      );

      expect(error.kind, TmuxKeySendFailureKind.timeout);
      _expectSafeException(
        error,
        sensitiveText,
        paneId,
        client.executedCommand,
      );
      _expectCommandDoesNotContainSensitiveText(
        client.executedCommand,
        sensitiveText,
      );
      expect(channel.waitTimeout, const Duration(milliseconds: 1));
      expect(channel.cancelCount, 1);
      expect(channel.events, <_FakeEvent>[
        _FakeEvent.execute,
        _FakeEvent.closeStdin,
        _FakeEvent.wait,
        _FakeEvent.cancel,
      ]);
    });

    test(
      'never-completing execute is boundary timed out before channel exists',
      () async {
        const String paneId = '%secret-pane';
        const String sensitiveText = 'terminal input leaked by execute timeout';
        final _FakeSshExecChannel channel = _FakeSshExecChannel();
        final _FakeSshExecClient client = _FakeSshExecClient(
          channel: channel,
          neverCompletingExecute: true,
        );
        final TmuxKeySender sender = TmuxKeySender(
          client: client,
          timeout: const Duration(milliseconds: 1),
        );

        final TmuxKeySendException error = await _captureKeySendFailure(
          sender.sendKeyChord(
            paneId,
            TmuxKeyChord.special(TmuxSpecialKey.down),
          ),
        );

        expect(error.kind, TmuxKeySendFailureKind.timeout);
        _expectSafeException(
          error,
          sensitiveText,
          paneId,
          client.executedCommand,
        );
        _expectCommandDoesNotContainSensitiveText(
          client.executedCommand,
          sensitiveText,
        );
        expect(channel.cancelCount, 0);
        expect(channel.events, <_FakeEvent>[_FakeEvent.execute]);
      },
    );

    test('late-completing execute is canceled after timeout', () async {
      const String paneId = '%secret-pane';
      const String sensitiveText = 'terminal input leaked by late execute';
      final Completer<SshExecChannel> executeCompleter =
          Completer<SshExecChannel>();
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(
        channel: channel,
        executeCompleter: executeCompleter,
      );
      final TmuxKeySender sender = TmuxKeySender(
        client: client,
        timeout: const Duration(milliseconds: 1),
      );

      final TmuxKeySendException error = await _captureKeySendFailure(
        sender.sendKeyChord(paneId, TmuxKeyChord.special(TmuxSpecialKey.down)),
      );

      expect(error.kind, TmuxKeySendFailureKind.timeout);
      _expectSafeException(
        error,
        sensitiveText,
        paneId,
        client.executedCommand,
      );
      _expectCommandDoesNotContainSensitiveText(
        client.executedCommand,
        sensitiveText,
      );
      expect(channel.cancelCount, 0);
      expect(channel.events, <_FakeEvent>[_FakeEvent.execute]);

      executeCompleter.complete(channel);
      await pumpEventQueue();

      expect(channel.cancelCount, 1);
      expect(channel.events, <_FakeEvent>[
        _FakeEvent.execute,
        _FakeEvent.cancel,
      ]);
    });

    test(
      'literal terminal text belongs to TmuxPasteSshExecutor stdin path only',
      () async {
        const String paneId = '%safe-pane';
        const String sensitiveText = "echo 'safe'; rm -rf \$HOME\nsecret";
        final _FakeSshExecChannel channel = _FakeSshExecChannel();
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxKeySender sender = TmuxKeySender(client: client);

        await sender.sendKeyChord(
          paneId,
          TmuxKeyChord.special(TmuxSpecialKey.up, control: true, alt: true),
        );

        expect(client.executedCommand, TmuxCommands.sendKeys(paneId, 'C-M-Up'));
        _expectCommandDoesNotContainSensitiveText(
          client.executedCommand,
          sensitiveText,
        );
        expect(client.executedCommand, isNot(contains(' -l ')));
        expect(channel.writtenBytes, isEmpty);
      },
    );

    test('special chord uses tmux send-keys syntax', () async {
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxKeySender sender = TmuxKeySender(client: client);

      await sender.sendKeyChord(
        '%9',
        TmuxKeyChord.special(TmuxSpecialKey.left, control: true, alt: true),
      );

      expect(client.executedCommand, TmuxCommands.sendKeys('%9', 'C-M-Left'));
      expect(client.executedCommand, "tmux send-keys -t '%9' 'C-M-Left'");
    });

    test('semicolon key chord escapes the trailing tmux separator', () async {
      // `toTmuxKeyName()` yields a bare `;` for the semicolon key with no
      // modifiers; unescaped, tmux would parse it as a command separator and
      // the key would never be sent.
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxKeySender sender = TmuxKeySender(client: client);

      await sender.sendKeyChord('%1', TmuxKeyChord.character(';'));

      expect(client.executedCommand, TmuxCommands.sendKeys('%1', ';'));
      expect(client.executedCommand, r"tmux send-keys -t '%1' '\;'");
      expect(client.executedCommand, isNot(contains("';'")));
    });

    test('sendRawKeyName issues a non-literal named key command', () async {
      final _FakeSshExecChannel channel = _FakeSshExecChannel();
      final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
      final TmuxKeySender sender = TmuxKeySender(
        client: client,
        timeout: const Duration(seconds: 4),
      );

      await sender.sendRawKeyName('%3', 'C-c');

      expect(client.executedCommand, TmuxCommands.sendKeys('%3', 'C-c'));
      expect(client.executedCommand, "tmux send-keys -t '%3' 'C-c'");
      expect(client.executedCommand, isNot(contains(' -l ')));
      expect(channel.waitTimeout, const Duration(seconds: 4));
      expect(channel.events, <_FakeEvent>[
        _FakeEvent.execute,
        _FakeEvent.closeStdin,
        _FakeEvent.wait,
      ]);
      expect(channel.writtenBytes, isEmpty);
    });

    test(
      'sendRawKeyName passes pre-formatted names through unmodified',
      () async {
        final _FakeSshExecChannel channel = _FakeSshExecChannel();
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxKeySender sender = TmuxKeySender(client: client);

        for (final String name in <String>[
          'S-Enter',
          'BTab',
          'M-a',
          'BSpace',
        ]) {
          await sender.sendRawKeyName('%7', name);
          expect(client.executedCommand, TmuxCommands.sendKeys('%7', name));
          expect(client.executedCommand, isNot(contains(' -l ')));
        }
      },
    );

    test(
      'sendRawKeyName throws a sanitized exception on non-zero exit',
      () async {
        const String paneId = '%secret-pane';
        const String sensitiveText = 'named key input leaked by exit';
        final _FakeSshExecChannel channel = _FakeSshExecChannel(
          result: const SshExecResult(
            exitCode: 4,
            stdoutByteCount: 11,
            stderrByteCount: 13,
          ),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(channel: channel);
        final TmuxKeySender sender = TmuxKeySender(client: client);

        TmuxKeySendException? captured;
        try {
          await sender.sendRawKeyName(paneId, 'C-c');
        } on TmuxKeySendException catch (error) {
          captured = error;
        }

        expect(captured, isNotNull);
        expect(captured?.kind, TmuxKeySendFailureKind.nonZeroExit);
        expect(captured?.exitCode, 4);
        _expectSafeException(
          captured!,
          sensitiveText,
          paneId,
          client.executedCommand,
        );
        expect(client.executedCommand, isNot(contains(' -l ')));
      },
    );

    test(
      'cancels a late key channel before stdin close and sends fresh Enter',
      () async {
        int currentGeneration = 0;
        final Completer<SshExecChannel> lateChannel =
            Completer<SshExecChannel>();
        final _FakeSshExecChannel staleChannel = _FakeSshExecChannel();
        final TmuxKeySender staleSender = TmuxKeySender(
          client: _FakeSshExecClient(
            channel: staleChannel,
            executeCompleter: lateChannel,
          ),
        );
        final _GenerationOperationGuard staleGuard = _GenerationOperationGuard(
          operationGeneration: currentGeneration,
          currentGeneration: () => currentGeneration,
        );

        final Future<void> staleOperation = staleSender.sendRawKeyName(
          '%1',
          'Enter',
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
        expect(staleChannel.cancelCount, 1);

        final _FakeSshExecChannel freshChannel = _FakeSshExecChannel();
        final TmuxKeySender freshSender = TmuxKeySender(
          client: _FakeSshExecClient(channel: freshChannel),
        );
        final _GenerationOperationGuard freshGuard = _GenerationOperationGuard(
          operationGeneration: currentGeneration,
          currentGeneration: () => currentGeneration,
        );

        await freshSender.sendRawKeyName(
          '%1',
          'Enter',
          operationGuard: freshGuard,
        );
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
    this.executeCompleter,
    this.neverCompletingExecute = false,
  });

  final _FakeSshExecChannel channel;
  final Exception? executeFailure;
  final Completer<SshExecChannel>? executeCompleter;
  final bool neverCompletingExecute;
  String? executedCommand;

  @override
  Future<SshExecChannel> execute(String command) async {
    channel.events.add(_FakeEvent.execute);
    executedCommand = command;

    final Exception? failure = executeFailure;
    if (failure != null) {
      throw failure;
    }

    final Completer<SshExecChannel>? completer = executeCompleter;
    if (completer != null) {
      return completer.future;
    }

    if (neverCompletingExecute) {
      return Completer<SshExecChannel>().future;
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
    this.closeFailure,
    this.waitFailure,
    this.neverCompletingWait = false,
    this.result = const SshExecResult(
      exitCode: 0,
      stdoutByteCount: 0,
      stderrByteCount: 0,
    ),
  });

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

Future<TmuxKeySendException> _captureKeySendFailure(
  Future<TmuxKeySendResult> future,
) async {
  try {
    await future;
  } on TmuxKeySendException catch (error) {
    return error;
  }

  fail('Expected TmuxKeySendException');
}

void _expectSafeException(
  TmuxKeySendException error,
  String sensitiveText,
  String paneId,
  String? command,
) {
  final String message = error.toString();
  final String? executedCommand = command;

  expect(message, isNot(contains(sensitiveText)));
  expect(message, isNot(contains(paneId)));
  if (executedCommand != null) {
    expect(message, isNot(contains(executedCommand)));
  }
  expect(message, isNot(contains('stdout')));
  expect(message, isNot(contains('stderr')));
  expect(message, isNot(contains('leaked')));
}

void _expectCommandDoesNotContainSensitiveText(
  String? command,
  String sensitiveText,
) {
  final String? executedCommand = command;

  expect(executedCommand, isNotNull);
  if (executedCommand == null) {
    return;
  }

  expect(executedCommand, isNot(contains(sensitiveText)));
}
