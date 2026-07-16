import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_key_input.dart';
import 'package:telemux/services/tmux/tmux_key_sender.dart';
import 'package:telemux/services/tmux/tmux_terminal_input_sender.dart';
import 'package:telemux/services/tmux/tmux_workspace_service.dart';

void main() {
  group('TmuxPaneTerminalController', () {
    test('selecting a target does not capture before the viewport lease', () {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'should not be read\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);

      container.read(tmuxPaneTerminalProvider.notifier).selectTarget(_target());

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.status, TmuxPaneTerminalStatus.idle);
      expect(state.target?.paneId, '%1');
      expect(client.outputCommands, isEmpty);
    });

    test('opening a pane captures bounded console content', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'first\nsecond\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);

      await container.read(tmuxPaneTerminalProvider.notifier).open(_target());

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.status, TmuxPaneTerminalStatus.ready);
      expect(state.content?.lines, <String>['first', 'second']);
      expect(state.target?.display.paneLabel, 'Pane 1');
      expect(client.outputCommands, <String>[command]);
      expect(client.maxStdoutBytes, <int>[
        TmuxWorkspaceService.paneConsoleMaxStdoutBytes,
      ]);
    });

    test(
      'reads a larger capture-lines setting into the window and byte cap',
      () async {
        const int captureLines = 5000;
        final String command = TmuxCommands.capturePane(
          '%1',
          visibleLineCount: 32,
          lineLimit: captureLines,
        );
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: 'first\nsecond\n')],
          },
        );
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
          captureLines: captureLines,
        );
        addTearDown(container.dispose);

        await container.read(tmuxPaneTerminalProvider.notifier).open(_target());

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(state.status, TmuxPaneTerminalStatus.ready);
        expect(client.outputCommands, <String>[command]);
        expect(client.maxStdoutBytes, <int>[
          TmuxWorkspaceService.maxStdoutBytesForCaptureLines(5000),
        ]);
      },
    );

    test('protected text input writes stdin and recaptures pane', () async {
      const String payload = 'secret \$(whoami)\nпривет';
      final String encodedPayload = base64.encode(utf8.encode(payload));
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[
            _output(stdout: 'before\n'),
            _output(stdout: 'after\n'),
          ],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.protected,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendText(payload);
      // The trailing capture is fire-and-forget now, so flush it before
      // asserting on the recaptured content.
      await pumpEventQueue();

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      final String inputCommand = client.execCommands.single;
      expect(state.inputMode, TerminalInputMode.protected);
      expect(state.content?.lines, <String>['after']);
      expect(client.lastExecChannel.writtenBytes, utf8.encode(payload));
      expect(inputCommand, contains('tmux load-buffer'));
      expect(inputCommand, isNot(contains(payload)));
      expect(inputCommand, isNot(contains(encodedPayload)));
      expect(inputCommand, isNot(contains('encoded=')));
      expect(inputCommand, isNot(contains('base64 -d')));
      expect(client.outputCommands, <String>[command, command]);
    });

    test(
      'direct text input uses literal send-keys and recaptures pane',
      () async {
        const String payload = 'echo direct input';
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'before\n'),
              _output(stdout: 'after direct\n'),
            ],
          },
        );
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        await controller.open(_target());
        await controller.sendText(payload);
        // Fire-and-forget trailing capture: flush before asserting on content.
        await pumpEventQueue();

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(
          client.execCommands.single,
          TmuxCommands.sendKeys('%1', payload, literal: true),
        );
        expect(client.lastExecChannel.writtenBytes, isEmpty);
        expect(client.lastExecChannel.stdinClosed, isTrue);
        expect(state.inputMode, TerminalInputMode.directKey);
        expect(state.content?.lines, <String>['after direct']);
        expect(client.outputCommands, <String>[command, command]);
      },
    );

    test('special key input uses named key path and recaptures pane', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[
            _output(stdout: 'before\n'),
            _output(stdout: 'after key\n'),
          ],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendKeyChord(
        TmuxKeyChord.special(TmuxSpecialKey.escape, control: true),
      );
      // Fire-and-forget trailing capture: flush before asserting on content.
      await pumpEventQueue();

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(
        client.execCommands.single,
        TmuxCommands.sendKeys('%1', 'C-Escape'),
      );
      expect(client.lastExecChannel.stdinClosed, isTrue);
      expect(state.content?.lines, <String>['after key']);
    });

    test('capture failure is sanitized without stale fresh content', () async {
      const String sensitiveOutput = 'secret terminal output /home/me';
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          _captureCommand('%1'): <SshExecOutput>[
            _output(exitCode: 1, stdout: sensitiveOutput),
          ],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);

      await container.read(tmuxPaneTerminalProvider.notifier).open(_target());

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.status, TmuxPaneTerminalStatus.failure);
      expect(state.content, isNull);
      expect(state.failure?.kind, TmuxPaneTerminalFailureKind.captureFailed);
      _expectSafeFailure(state.failure.toString(), sensitiveOutput);
    });

    test('unexpected text input failure is sanitized', () async {
      const String sensitiveOutput = 'secret input payload /home/me';
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
        inputSenderFactory: (SshExecClient client) {
          throw StateError(sensitiveOutput);
        },
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendText(sensitiveOutput);

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.failure?.kind, TmuxPaneTerminalFailureKind.inputFailed);
      expect(
        state.failure?.inputFailureKind,
        TmuxTerminalInputFailureKind.executeFailed,
      );
      _expectSafeFailure(state.failure.toString(), sensitiveOutput);
    });

    test('stale open result does not overwrite a newer target', () async {
      final _CompletingSshExecClient client = _CompletingSshExecClient();
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );
      final TmuxPaneTerminalTarget first = _target();
      final TmuxPaneTerminalTarget second = _target(
        paneId: '%2',
        paneLabel: 'Pane 2',
      );

      final Future<void> firstOpen = controller.open(first);
      await pumpEventQueue();
      final Future<void> secondOpen = controller.open(second);
      await pumpEventQueue();

      client.complete(_captureCommand('%1'), _output(stdout: 'old\n'));
      client.complete(_captureCommand('%2'), _output(stdout: 'new\n'));
      await Future.wait(<Future<void>>[firstOpen, secondOpen]);

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.target, second);
      expect(state.content?.lines, <String>['new']);
    });

    test('stale input auto-capture does not overwrite newer input', () async {
      final String command = _captureCommand('%1');
      final _CompletingSshExecClient client = _CompletingSshExecClient();
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      final Future<void> open = controller.open(_target());
      await pumpEventQueue();
      client.complete(command, _output(stdout: 'initial\n'));
      await open;

      final Future<void> firstInput = controller.sendText('first input');
      await pumpEventQueue();
      client.lastExecChannel.completeSuccess();
      await pumpEventQueue();

      final Future<void> secondInput = controller.sendText('second input');
      await pumpEventQueue();

      client.complete(command, _output(stdout: 'after first\n'));
      await firstInput;

      final TmuxPaneTerminalState duringSecondInput = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(duringSecondInput.isSendingInput, isTrue);
      expect(duringSecondInput.content?.lines, <String>['initial']);

      client.lastExecChannel.completeSuccess();
      await pumpEventQueue();
      client.complete(command, _output(stdout: 'after second\n'));
      await secondInput;
      // Fire-and-forget trailing capture: flush so the fresh capture writes the
      // recaptured content before asserting.
      await pumpEventQueue();

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.isSendingInput, isFalse);
      expect(state.content?.lines, <String>['after second']);
    });

    test('late capture after provider dispose is ignored', () async {
      final String command = _captureCommand('%1');
      final _CompletingSshExecClient client = _CompletingSshExecClient();
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      final Future<void> open = controller.open(_target());
      await pumpEventQueue();
      container.dispose();

      client.complete(command, _output(stdout: 'late\n'));
      await open;
    });

    test(
      'cancelled capture cannot publish and a fresh lease capture succeeds',
      () async {
        final String command = _captureCommand('%1');
        final _CompletingSshExecClient client = _CompletingSshExecClient();
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        controller.selectTarget(_target());
        final Future<void> staleCapture = controller.captureActivePane();
        await pumpEventQueue();

        controller.cancelActiveTargetOperations();
        final TmuxPaneTerminalState cancelled = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(cancelled.status, TmuxPaneTerminalStatus.idle);
        expect(cancelled.isCapturing, isFalse);
        expect(cancelled.isPolling, isFalse);

        client.complete(command, _output(stdout: 'stale\n'));
        await staleCapture;
        final TmuxPaneTerminalState afterStale = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(afterStale.status, TmuxPaneTerminalStatus.idle);
        expect(afterStale.content, isNull);

        final Future<void> freshCapture = controller.captureActivePane();
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'fresh\n'));
        await freshCapture;

        final TmuxPaneTerminalState afterFresh = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(afterFresh.status, TmuxPaneTerminalStatus.ready);
        expect(afterFresh.content?.lines, <String>['fresh']);
      },
    );

    test(
      'invalidated input does not publish a stale result or recapture',
      () async {
        final String command = _captureCommand('%1');
        final _CompletingSshExecClient client = _CompletingSshExecClient();
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        final Future<void> open = controller.open(_target());
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'initial\n'));
        await open;

        final Future<void> staleInput = controller.sendText('G0 input');
        await pumpEventQueue();
        controller.cancelActiveTargetOperations();
        client.lastExecChannel.completeSuccess();
        await staleInput;
        await pumpEventQueue();

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(state.failure, isNull);
        expect(state.isSendingInput, isFalse);
        expect(state.isSendingKey, isFalse);
        expect(state.isCapturing, isFalse);
        expect(state.content?.lines, <String>['initial']);
        expect(client.outputCommands, <String>[command]);
      },
    );

    test('a completed text send clears the sending flag', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[
            _output(stdout: 'before\n'),
            _output(stdout: 'after\n'),
          ],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendText('ls');
      // Fire-and-forget trailing capture: flush so isCapturing settles and the
      // recaptured content lands before asserting.
      await pumpEventQueue();

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.isSendingInput, isFalse);
      expect(state.isCapturing, isFalse);
      expect(state.isPolling, isFalse);
      expect(state.content?.lines, <String>['after']);
    });

    test(
      'sendText resolves without waiting for a slow trailing capture',
      () async {
        final String command = _captureCommand('%1');
        final _CompletingSshExecClient client = _CompletingSshExecClient();
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        final Future<void> open = controller.open(_target());
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'initial\n'));
        await open;

        // Send text but resolve only the send's exec channel; the trailing
        // capture's `executeForOutput` is left pending (a slow capture).
        final Future<void> send = controller.sendText('ls');
        bool sendResolved = false;
        unawaited(
          send.then((_) {
            sendResolved = true;
          }),
        );
        await pumpEventQueue();
        client.lastExecChannel.completeSuccess();
        await pumpEventQueue();

        // The send resolved even though the capture is still in flight. The
        // pre-fix code awaited the trailing capture, so `send` would still be
        // pending here (this assertion would fail).
        expect(sendResolved, isTrue);

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        // Reliability preserved: the literal send actually executed and its
        // in-flight flag cleared.
        expect(
          client.execCommands.single,
          TmuxCommands.sendKeys('%1', 'ls', literal: true),
        );
        expect(state.isSendingInput, isFalse);
        // The capture is still pending, so the pre-send content is unchanged and
        // the capture flag stays up — the send did not block on it.
        expect(state.isCapturing, isTrue);
        expect(state.content?.lines, <String>['initial']);

        // Complete the slow capture so its timeout guard timer is cancelled.
        client.complete(command, _output(stdout: 'after\n'));
        await pumpEventQueue();
      },
    );

    test('a text send that throws still clears the sending flag', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
        inputSenderFactory: (SshExecClient client) {
          throw const TmuxTerminalInputException(
            kind: TmuxTerminalInputFailureKind.executeFailed,
          );
        },
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendText('ls');

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.failure?.kind, TmuxPaneTerminalFailureKind.inputFailed);
      expect(state.isSendingInput, isFalse);
      expect(state.isCapturing, isFalse);
      expect(state.isPolling, isFalse);
    });

    test(
      'a text send superseded by a key chord never pins a send flag',
      () async {
        final String command = _captureCommand('%1');
        final _CompletingSshExecClient client = _CompletingSshExecClient();
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        final Future<void> open = controller.open(_target());
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'initial\n'));
        await open;

        // A: a text send that is left in flight (isSendingInput becomes true).
        final Future<void> textSend = controller.sendText('typed');
        await pumpEventQueue();
        expect(container.read(tmuxPaneTerminalProvider).isSendingInput, isTrue);

        // B: a newer key chord supersedes A before A's send resolves. B owns a
        // different in-flight flag, so nothing else will clear A's flag.
        final Future<void> keySend = controller.sendKeyChord(
          TmuxKeyChord.special(TmuxSpecialKey.escape),
        );
        await pumpEventQueue();

        // Resolve A's now-superseded send: its write-guard fails.
        client.execChannels[0].completeSuccess();
        await pumpEventQueue();

        // Settle B fully (send + trailing capture).
        client.execChannels[1].completeSuccess();
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'after key\n'));
        await Future.wait(<Future<void>>[textSend, keySend]);
        // B's trailing capture is fire-and-forget: flush so isCapturing settles.
        await pumpEventQueue();

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(state.isSendingInput, isFalse);
        expect(state.isSendingKey, isFalse);
        expect(state.isCapturing, isFalse);
        expect(state.isPolling, isFalse);
      },
    );

    test('a completed key chord clears the sending flag', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[
            _output(stdout: 'before\n'),
            _output(stdout: 'after key\n'),
          ],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendKeyChord(
        TmuxKeyChord.special(TmuxSpecialKey.escape),
      );
      // Fire-and-forget trailing capture: flush so isCapturing settles and the
      // recaptured content lands before asserting.
      await pumpEventQueue();

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.isSendingKey, isFalse);
      expect(state.isCapturing, isFalse);
      expect(state.isPolling, isFalse);
      expect(state.content?.lines, <String>['after key']);
    });

    test('a key chord that throws still clears the sending flag', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
        keySenderFactory: (SshExecClient client) {
          throw const TmuxKeySendException(
            kind: TmuxKeySendFailureKind.executeFailed,
          );
        },
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendKeyChord(
        TmuxKeyChord.special(TmuxSpecialKey.escape),
      );

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.failure?.kind, TmuxPaneTerminalFailureKind.keyFailed);
      expect(state.isSendingKey, isFalse);
      expect(state.isCapturing, isFalse);
      expect(state.isPolling, isFalse);
    });

    test(
      'a key chord superseded by a text send never pins a send flag',
      () async {
        final String command = _captureCommand('%1');
        final _CompletingSshExecClient client = _CompletingSshExecClient();
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        final Future<void> open = controller.open(_target());
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'initial\n'));
        await open;

        // A: a key chord left in flight (isSendingKey becomes true).
        final Future<void> keySend = controller.sendKeyChord(
          TmuxKeyChord.special(TmuxSpecialKey.escape),
        );
        await pumpEventQueue();
        expect(container.read(tmuxPaneTerminalProvider).isSendingKey, isTrue);

        // B: a newer text send supersedes A before A's send resolves.
        final Future<void> textSend = controller.sendText('typed');
        await pumpEventQueue();

        // Resolve A's now-superseded send: its write-guard fails.
        client.execChannels[0].completeSuccess();
        await pumpEventQueue();

        // Settle B fully (send + trailing capture).
        client.execChannels[1].completeSuccess();
        await pumpEventQueue();
        client.complete(command, _output(stdout: 'after text\n'));
        await Future.wait(<Future<void>>[keySend, textSend]);
        // B's trailing capture is fire-and-forget: flush so isCapturing settles.
        await pumpEventQueue();

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(state.isSendingKey, isFalse);
        expect(state.isSendingInput, isFalse);
        expect(state.isCapturing, isFalse);
        expect(state.isPolling, isFalse);
      },
    );

    test(
      'sendLiteral streams a literal send without recapturing the pane',
      () async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: 'before\n')],
          },
        );
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        await controller.open(_target());
        await controller.sendLiteral('ls');

        final TmuxPaneTerminalState state = container.read(
          tmuxPaneTerminalProvider,
        );
        expect(
          client.execCommands.single,
          TmuxCommands.sendKeys('%1', 'ls', literal: true),
        );
        expect(client.lastExecChannel.stdinClosed, isTrue);
        // Fire-and-forget: no per-keystroke capture, only the initial open capture.
        expect(client.outputCommands, <String>[command]);
        expect(state.status, TmuxPaneTerminalStatus.ready);
        expect(state.isSendingInput, isFalse);
        expect(state.isSendingKey, isFalse);
      },
    );

    test('sendRawKey streams a named key without recapturing the pane', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      await controller.sendRawKey('C-c');

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(client.execCommands.single, TmuxCommands.sendKeys('%1', 'C-c'));
      expect(client.execCommands.single, isNot(contains(' -l ')));
      expect(client.lastExecChannel.stdinClosed, isTrue);
      // Fire-and-forget: no per-keystroke capture, only the initial open capture.
      expect(client.outputCommands, <String>[command]);
      expect(state.status, TmuxPaneTerminalStatus.ready);
      expect(state.isSendingKey, isFalse);
      expect(state.isSendingInput, isFalse);
    });

    test(
      'sendRawKey passes pre-formatted key names through unmodified',
      () async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: 'before\n')],
          },
        );
        final ProviderContainer container = _container(
          client,
          inputMode: TerminalInputMode.directKey,
        );
        addTearDown(container.dispose);
        final TmuxPaneTerminalController controller = container.read(
          tmuxPaneTerminalProvider.notifier,
        );

        await controller.open(_target());
        await controller.sendRawKey('S-Enter');
        await controller.sendRawKey('BTab');

        expect(client.execCommands, <String>[
          TmuxCommands.sendKeys('%1', 'S-Enter'),
          TmuxCommands.sendKeys('%1', 'BTab'),
        ]);
        for (final String executed in client.execCommands) {
          expect(executed, isNot(contains(' -l ')));
        }
      },
    );

    test('sendLiteral surfaces a failure without disabling the bar', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
        inputSenderFactory: (SshExecClient client) {
          throw const TmuxTerminalInputException(
            kind: TmuxTerminalInputFailureKind.executeFailed,
          );
        },
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      final TmuxPaneTerminalTarget openedTarget = container
          .read(tmuxPaneTerminalProvider)
          .target!;
      await controller.sendLiteral('ls');

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.failure?.kind, TmuxPaneTerminalFailureKind.inputFailed);
      expect(state.isSendingInput, isFalse);
      // Bar-enable inputs stay intact: not forced to disconnected.
      expect(state.status, TmuxPaneTerminalStatus.ready);
      expect(state.target, openedTarget);
    });

    test('sendRawKey surfaces a failure without disabling the bar', () async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      final ProviderContainer container = _container(
        client,
        inputMode: TerminalInputMode.directKey,
        keySenderFactory: (SshExecClient client) {
          throw const TmuxKeySendException(
            kind: TmuxKeySendFailureKind.executeFailed,
          );
        },
      );
      addTearDown(container.dispose);
      final TmuxPaneTerminalController controller = container.read(
        tmuxPaneTerminalProvider.notifier,
      );

      await controller.open(_target());
      final TmuxPaneTerminalTarget openedTarget = container
          .read(tmuxPaneTerminalProvider)
          .target!;
      await controller.sendRawKey('C-c');

      final TmuxPaneTerminalState state = container.read(
        tmuxPaneTerminalProvider,
      );
      expect(state.failure?.kind, TmuxPaneTerminalFailureKind.keyFailed);
      expect(state.isSendingKey, isFalse);
      // Bar-enable inputs stay intact: not forced to disconnected.
      expect(state.status, TmuxPaneTerminalStatus.ready);
      expect(state.target, openedTarget);
    });
  });
}

ProviderContainer _container(
  SshExecClient client, {
  required TerminalInputMode inputMode,
  int? captureLines,
  TmuxTerminalInputSenderFactory? inputSenderFactory,
  TmuxPaneTerminalKeySenderFactory? keySenderFactory,
}) {
  final InMemoryTerminalSettingsRepository settingsRepository =
      InMemoryTerminalSettingsRepository(
        initialInputMode: inputMode,
        initialCaptureLines: captureLines,
      );

  return ProviderContainer(
    overrides: [
      tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
        return client;
      }),
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return settingsRepository;
      }),
      if (inputSenderFactory != null)
        tmuxTerminalInputSenderFactoryProvider.overrideWith((Ref ref) {
          return inputSenderFactory;
        }),
      if (keySenderFactory != null)
        tmuxPaneTerminalKeySenderFactoryProvider.overrideWith((Ref ref) {
          return keySenderFactory;
        }),
    ],
  );
}

TmuxPaneTerminalTarget _target({
  String paneId = '%1',
  String paneLabel = 'Pane 1',
}) {
  return TmuxPaneTerminalTarget(
    sessionId: r'$0',
    paneId: paneId,
    display: TmuxPaneTerminalDisplay(
      sessionLabel: 'Session',
      windowLabel: 'Window 1',
      paneLabel: paneLabel,
    ),
    visibleLineCount: 32,
  );
}

String _captureCommand(String paneId) {
  return TmuxCommands.capturePane(
    paneId,
    visibleLineCount: 32,
    lineLimit: TmuxCommands.paneConsoleLineLimit,
  );
}

SshExecOutput _output({
  int? exitCode = 0,
  required String stdout,
  String stderr = '',
}) {
  return SshExecOutput(exitCode: exitCode, stdout: stdout, stderr: stderr);
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({required Map<String, List<SshExecOutput>> outputs})
    : outputs = outputs.map((String key, List<SshExecOutput> value) {
        return MapEntry<String, List<SshExecOutput>>(
          key,
          List<SshExecOutput>.of(value),
        );
      });

  final Map<String, List<SshExecOutput>> outputs;
  final List<String> outputCommands = <String>[];
  final List<int> maxStdoutBytes = <int>[];
  final List<String> execCommands = <String>[];
  final List<_FakeSshExecChannel> execChannels = <_FakeSshExecChannel>[];

  _FakeSshExecChannel get lastExecChannel => execChannels.last;

  @override
  Future<SshExecChannel> execute(String command) async {
    final _FakeSshExecChannel channel = _FakeSshExecChannel(
      result: const SshExecResult(
        exitCode: 0,
        stdoutByteCount: 0,
        stderrByteCount: 0,
      ),
    );
    execCommands.add(command);
    execChannels.add(channel);
    return channel;
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) async {
    outputCommands.add(command);
    this.maxStdoutBytes.add(maxStdoutBytes);
    final List<SshExecOutput>? queue = outputs[command];
    if (queue == null || queue.isEmpty) {
      throw StateError('unexpected capture command');
    }

    return queue.removeAt(0);
  }
}

final class _CompletingSshExecClient implements SshExecClient {
  final Map<String, Completer<SshExecOutput>> _outputs =
      <String, Completer<SshExecOutput>>{};
  final List<String> outputCommands = <String>[];
  final List<String> execCommands = <String>[];
  final List<_CompletingSshExecChannel> execChannels =
      <_CompletingSshExecChannel>[];

  _CompletingSshExecChannel get lastExecChannel {
    if (execChannels.isEmpty) {
      throw StateError('missing exec channel');
    }

    return execChannels.last;
  }

  @override
  Future<SshExecChannel> execute(String command) async {
    final _CompletingSshExecChannel channel = _CompletingSshExecChannel();
    execCommands.add(command);
    execChannels.add(channel);
    return channel;
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    outputCommands.add(command);
    final Completer<SshExecOutput> completer = Completer<SshExecOutput>();
    _outputs[command] = completer;
    return completer.future;
  }

  void complete(String command, SshExecOutput output) {
    final Completer<SshExecOutput>? completer = _outputs[command];
    if (completer == null) {
      throw StateError('missing capture command');
    }

    completer.complete(output);
  }
}

final class _CompletingSshExecChannel implements SshExecChannel {
  final Completer<SshExecResult> _result = Completer<SshExecResult>();
  bool stdinClosed = false;
  Duration? waitTimeout;
  List<int> writtenBytes = <int>[];

  @override
  Future<void> writeStdin(List<int> bytes) async {
    writtenBytes = List<int>.unmodifiable(bytes);
  }

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
  }

  @override
  Future<SshExecResult> wait({required Duration timeout}) {
    waitTimeout = timeout;
    return _result.future;
  }

  @override
  Future<void> cancel() async {}

  void completeSuccess() {
    _result.complete(
      const SshExecResult(exitCode: 0, stdoutByteCount: 0, stderrByteCount: 0),
    );
  }
}

final class _FakeSshExecChannel implements SshExecChannel {
  _FakeSshExecChannel({required this.result});

  final SshExecResult result;
  bool stdinClosed = false;
  Duration? waitTimeout;
  List<int> writtenBytes = <int>[];

  @override
  Future<void> writeStdin(List<int> bytes) async {
    writtenBytes = List<int>.unmodifiable(bytes);
  }

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
  }

  @override
  Future<SshExecResult> wait({required Duration timeout}) async {
    waitTimeout = timeout;
    return result;
  }

  @override
  Future<void> cancel() async {}
}

void _expectSafeFailure(String failureText, String sensitiveOutput) {
  expect(failureText, isNot(contains(sensitiveOutput)));
  expect(failureText, isNot(contains('/home/me')));
  expect(failureText, isNot(contains('secret terminal output')));
  expect(failureText, isNot(contains('stdout')));
  expect(failureText, isNot(contains('stderr')));
  expect(failureText, isNot(contains('%1')));
}
