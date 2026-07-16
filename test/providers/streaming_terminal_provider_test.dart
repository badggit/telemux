import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/streaming_terminal_provider.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/terminal/guarded_streaming_terminal.dart';
import 'package:xterm/xterm.dart' show MouseMode, Terminal;

void main() {
  group('StreamingTerminalController', () {
    test('build exposes an idle state and a stable current terminal engine',
        () {
      final _Harness harness = _harness();

      expect(harness.status, StreamingTerminalStatus.idle);
      // The terminal reference is stable across reads (created once).
      expect(harness.controller.terminal, same(harness.controller.terminal));
    });

    test('each open replaces terminal modes, content, and callbacks', () async {
      final _FakeShellSession firstSession = _FakeShellSession();
      final _FakeShellSession secondSession = _FakeShellSession();
      addTearDown(secondSession.dispose);
      final _Harness harness = _harness(firstSession);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: firstSession),
      );
      final Terminal first = harness.controller.terminal;
      first.write(
        '\x1b[?1049h\x1b[?1002h\x1b[?2004h\x1b[?1h\x1b=secret',
      );
      expect(first.isUsingAltBuffer, isTrue);
      expect(first.mouseMode, isNot(MouseMode.none));
      expect(first.bracketedPasteMode, isTrue);
      expect(first.cursorKeysMode, isTrue);
      expect(first.appKeypadMode, isTrue);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: secondSession),
      );
      final Terminal second = harness.controller.terminal;

      expect(second, isNot(same(first)));
      expect(second.isUsingAltBuffer, isFalse);
      expect(second.mouseMode, MouseMode.none);
      expect(second.bracketedPasteMode, isFalse);
      expect(second.cursorKeysMode, isFalse);
      expect(second.appKeypadMode, isFalse);
      expect(second.buffer.getText(), isNot(contains('secret')));
      expect(first.onOutput, isNull);
      expect(first.onResize, isNull);

      first.textInput('stale');
      first.resize(120, 40);
      expect(secondSession.writes, isEmpty);
      expect(secondSession.resizes, isEmpty);
    });

    test('streams decoded output into the terminal and forwards typed input',
        () async {
      final _FakeShellSession session = _FakeShellSession();
      final _Harness harness = _harness(session);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: session),
      );
      expect(harness.status, StreamingTerminalStatus.streaming);

      // Remote bytes for "hi" land in the terminal buffer.
      session.emit(<int>[0x68, 0x69]);
      await pumpEventQueue();
      expect(harness.controller.terminal.buffer.getText(), contains('hi'));

      // User keystrokes flow back out through the session as encoded bytes.
      harness.controller.terminal.textInput('x');
      final String forwarded = String.fromCharCodes(
        session.writes.expand<int>((Uint8List bytes) => bytes),
      );
      expect(forwarded, 'x');
    });

    test('rejects a delayed root-generation callback after a later unlock',
        () async {
      final _FakeShellSession session = _FakeShellSession();
      final _Harness harness = _harness(session);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: session),
      );
      final Terminal terminal = harness.controller.terminal;
      final void Function(String)? delayedGenerationZeroOutput =
          terminal.onOutput;
      expect(delayedGenerationZeroOutput, isNotNull);

      terminal.textInput('g0');
      expect(
        String.fromCharCodes(
          session.writes.expand<int>((Uint8List bytes) => bytes),
        ),
        'g0',
      );

      harness.controller.setRootAccessAllowed(false);
      delayedGenerationZeroOutput!('locked');
      terminal.textInput('locked-terminal');
      expect(
        String.fromCharCodes(
          session.writes.expand<int>((Uint8List bytes) => bytes),
        ),
        'g0',
      );

      harness.controller.setRootAccessAllowed(true);
      delayedGenerationZeroOutput('stale-after-g1');
      expect(
        String.fromCharCodes(
          session.writes.expand<int>((Uint8List bytes) => bytes),
        ),
        'g0',
      );

      terminal.textInput('g1');
      expect(
        String.fromCharCodes(
          session.writes.expand<int>((Uint8List bytes) => bytes),
        ),
        'g0g1',
      );
    });

    test('transitions idle -> connecting -> streaming -> closed', () async {
      final _FakeShellSession session = _FakeShellSession();
      final Completer<SshShellSession> openCompleter =
          Completer<SshShellSession>();
      final _Harness harness = _harness(session);

      expect(harness.status, StreamingTerminalStatus.idle);

      final Future<StreamingTerminalOpenOutcome> opening =
          harness.controller.openShell(
        _FakeInteractiveClient(openCompleter: openCompleter),
      );
      await pumpEventQueue();
      expect(harness.status, StreamingTerminalStatus.connecting);

      openCompleter.complete(session);
      await opening;
      expect(harness.status, StreamingTerminalStatus.streaming);

      // The remote closing its output stream drives the terminal to closed.
      await session.closeOutput();
      await pumpEventQueue();
      expect(harness.status, StreamingTerminalStatus.closed);
      expect(session.closed, isTrue);
      expect(session.outputCancelled, isTrue);
    });

    test('debounces viewport resizes and forwards only the last dimensions',
        () {
      fakeAsync((FakeAsync async) {
        // Everything (stream subscription, timers, teardown) stays inside the
        // fake zone so no cross-zone stream cancel can hang the test.
        final _FakeShellSession session = _FakeShellSession();
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);

        unawaited(
          controller.openShell(_FakeInteractiveClient(session: session)),
        );
        // Let the open future resolve so the session is wired up.
        async.flushMicrotasks();
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        // Five rapid resizes within the debounce window collapse to one.
        controller.resizeViewport(10, 20);
        controller.resizeViewport(11, 21);
        controller.resizeViewport(12, 22);
        controller.resizeViewport(13, 23);
        controller.resizeViewport(80, 24);
        async.elapse(const Duration(milliseconds: 150));

        expect(session.resizes, <(int, int)>[(80, 24)]);

        unawaited(controller.disposeSession());
        async.flushMicrotasks();
        container.dispose();
        async.flushMicrotasks();
      });
    });

    test('drops output and replaces the engine after disposeSession', () async {
      final _FakeShellSession session = _FakeShellSession();
      final _Harness harness = _harness(session);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: session),
      );
      session.emit(<int>[0x68, 0x69]);
      await pumpEventQueue();
      expect(harness.controller.terminal.buffer.getText(), contains('hi'));

      final Terminal oldTerminal = harness.controller.terminal;
      await harness.controller.disposeSession();
      expect(session.closed, isTrue);
      expect(session.outputCancelled, isTrue);
      expect(oldTerminal.onOutput, isNull);
      expect(oldTerminal.onResize, isNull);

      // Bytes emitted after teardown never reach the fresh terminal.
      session.emit(<int>[0x78]);
      await pumpEventQueue();
      final Terminal newTerminal = harness.controller.terminal;
      expect(newTerminal, isNot(same(oldTerminal)));
      expect(newTerminal.buffer.getText(), isNot(contains('hi')));
      expect(newTerminal.buffer.getText(), isNot(contains('x')));
    });

    test('foreground close completes after its command wrapper exits',
        () async {
      final _FakeShellSession session = _FakeShellSession(
        completeDoneOnClose: false,
      );
      addTearDown(session.dispose);
      final _Harness harness = _harness();

      await harness.controller.openCommand(
        _FakeInteractiveClient(commandSession: session),
        'tmux attach-session',
      );
      final Terminal oldTerminal = harness.controller.terminal;

      final Future<StreamingTerminalCloseOutcome> closing =
          harness.controller.closeForNavigation();
      await pumpEventQueue();

      expect(session.closed, isTrue);
      expect(session.outputCancelled, isTrue);
      expect(oldTerminal.onOutput, isNull);
      expect(oldTerminal.onResize, isNull);

      session.completeDone();
      expect(
        await closing,
        StreamingTerminalCloseOutcome.completed,
      );
    });

    test('foreground close reports a bounded timeout without restoring output',
        () {
      fakeAsync((FakeAsync async) {
        final _FakeShellSession session = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);
        StreamingTerminalCloseOutcome? outcome;

        unawaited(
          controller.openCommand(
            _FakeInteractiveClient(commandSession: session),
            'tmux attach-session',
          ),
        );
        async.flushMicrotasks();
        unawaited(
          controller.closeForNavigation().then(
            (StreamingTerminalCloseOutcome value) {
              outcome = value;
            },
          ),
        );
        async.flushMicrotasks();

        expect(session.closed, isTrue);
        expect(outcome, isNull);
        async.elapse(const Duration(milliseconds: 499));
        async.flushMicrotasks();
        expect(outcome, isNull);

        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(outcome, StreamingTerminalCloseOutcome.timedOut);

        session.emit(<int>[0x78]);
        async.flushMicrotasks();
        expect(
          controller.terminal.buffer.getText(),
          isNot(contains('x')),
        );

        session.completeDone();
        async.flushMicrotasks();
        container.dispose();
        unawaited(session.dispose());
      });
    });

    test('a never-done command releases the next command after its deadline',
        () {
      fakeAsync((FakeAsync async) {
        final _FakeShellSession first = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final _FakeShellSession second = _FakeShellSession();
        final _FakeInteractiveClient firstClient = _FakeInteractiveClient(
          commandSession: first,
        );
        final _FakeInteractiveClient secondClient = _FakeInteractiveClient(
          commandSession: second,
        );
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);
        StreamingTerminalCloseOutcome? outcome;

        unawaited(controller.openCommand(firstClient, 'tmux attach-session'));
        async.flushMicrotasks();
        unawaited(
          controller.closeForNavigation().then(
            (StreamingTerminalCloseOutcome value) {
              outcome = value;
            },
          ),
        );
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 500));
        async.flushMicrotasks();
        expect(outcome, StreamingTerminalCloseOutcome.timedOut);

        unawaited(controller.openCommand(secondClient, 'tmux attach-session'));
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 0);
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.connecting,
        );

        async.elapse(const Duration(milliseconds: 1499));
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 0);

        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 1);
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        first.emit(<int>[0x78]);
        async.flushMicrotasks();
        expect(
          controller.terminal.buffer.getText(),
          isNot(contains('x')),
        );

        first.completeDone();
        async.flushMicrotasks();
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        container.dispose();
        unawaited(first.dispose());
        unawaited(second.dispose());
      });
    });

    test('normal command completion cancels its local gate deadline', () {
      fakeAsync((FakeAsync async) {
        final _FakeShellSession first = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final _FakeShellSession second = _FakeShellSession();
        final _FakeInteractiveClient secondClient = _FakeInteractiveClient(
          commandSession: second,
        );
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);

        unawaited(
          controller.openCommand(
            _FakeInteractiveClient(commandSession: first),
            'tmux attach-session',
          ),
        );
        async.flushMicrotasks();
        unawaited(controller.closeForNavigation());
        async.flushMicrotasks();

        unawaited(controller.openCommand(secondClient, 'tmux attach-session'));
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 0);

        first.completeDone();
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 1);
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        second.emit(<int>[0x73]);
        async.flushMicrotasks();
        expect(controller.terminal.buffer.getText(), contains('s'));

        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(second.closed, isFalse);
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        container.dispose();
        unawaited(first.dispose());
        unawaited(second.dispose());
      });
    });

    test('a plain shell opens while a command gate waits for its deadline', () {
      fakeAsync((FakeAsync async) {
        final _FakeShellSession command = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final _FakeShellSession shell = _FakeShellSession();
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);

        unawaited(
          controller.openCommand(
            _FakeInteractiveClient(commandSession: command),
            'tmux attach-session',
          ),
        );
        async.flushMicrotasks();
        unawaited(controller.closeForNavigation());
        async.flushMicrotasks();

        unawaited(
          controller.openShell(_FakeInteractiveClient(session: shell)),
        );
        async.flushMicrotasks();
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(shell.closed, isFalse);
        command.emit(<int>[0x78]);
        command.completeDone();
        async.flushMicrotasks();
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        container.dispose();
        unawaited(command.dispose());
        unawaited(shell.dispose());
      });
    });

    test('a stale command-open session blocks the next command until done',
        () async {
      final Completer<SshShellSession> firstOpen =
          Completer<SshShellSession>();
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeShellSession second = _FakeShellSession();
      final _Harness harness = _harness();
      final _FakeInteractiveClient firstClient = _FakeInteractiveClient(
        commandOpenCompleter: firstOpen,
      );
      final _FakeInteractiveClient secondClient = _FakeInteractiveClient(
        commandSession: second,
      );

      final Future<StreamingTerminalOpenOutcome> firstOpening =
          harness.controller.openCommand(
        firstClient,
        'tmux attach-session',
      );
      await pumpEventQueue();
      expect(firstClient.commandOpens, 1);

      final Future<StreamingTerminalOpenOutcome> secondOpening =
          harness.controller.openCommand(
        secondClient,
        'tmux attach-session',
      );
      await pumpEventQueue();
      expect(secondClient.commandOpens, 0);

      firstOpen.complete(first);
      await firstOpening.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('stale command open did not finish'),
      );
      await pumpEventQueue();
      expect(first.closed, isTrue);
      expect(secondClient.commandOpens, 0);

      first.completeDone();
      await secondOpening.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('next command did not open'),
      );
      expect(secondClient.commandOpens, 1);
      await harness.controller.disposeSession();
      await second.dispose().timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('second stream did not close'),
      );
    });

    test('navigation timeout during command open still gates a later command',
        () {
      fakeAsync((FakeAsync async) {
        final Completer<SshShellSession> firstOpen =
            Completer<SshShellSession>();
        final _FakeShellSession first = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final _FakeShellSession second = _FakeShellSession();
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);
        final _FakeInteractiveClient firstClient = _FakeInteractiveClient(
          commandOpenCompleter: firstOpen,
        );
        final _FakeInteractiveClient secondClient = _FakeInteractiveClient(
          commandSession: second,
        );
        StreamingTerminalCloseOutcome? outcome;

        unawaited(controller.openCommand(firstClient, 'tmux attach-session'));
        async.flushMicrotasks();
        expect(firstClient.commandOpens, 1);

        unawaited(
          controller.closeForNavigation().then(
            (StreamingTerminalCloseOutcome value) {
              outcome = value;
            },
          ),
        );
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 500));
        async.flushMicrotasks();
        expect(outcome, StreamingTerminalCloseOutcome.timedOut);

        unawaited(controller.openCommand(secondClient, 'tmux attach-session'));
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 0);

        firstOpen.complete(first);
        async.flushMicrotasks();
        expect(first.closed, isTrue);
        expect(secondClient.commandOpens, 0);

        first.completeDone();
        async.flushMicrotasks();
        expect(secondClient.commandOpens, 1);

        container.dispose();
        unawaited(first.dispose());
        unawaited(second.dispose());
      });
    });

    test('a command done error unblocks the next command without stale output',
        () async {
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeShellSession second = _FakeShellSession();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final _Harness harness = _harness();
      final _FakeInteractiveClient secondClient = _FakeInteractiveClient(
        commandSession: second,
      );

      await harness.controller.openCommand(
        _FakeInteractiveClient(commandSession: first),
        'tmux attach-session',
      );
      final Future<StreamingTerminalOpenOutcome> opening =
          harness.controller.openCommand(
        secondClient,
        'tmux attach-session',
      );
      await pumpEventQueue();
      expect(secondClient.commandOpens, 0);

      first.completeDoneError(StateError('remote command failed'));
      await opening.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('next command did not open'),
      );

      expect(secondClient.commandOpens, 1);
      first.emit(<int>[0x78]);
      await pumpEventQueue();
      expect(
        harness.controller.terminal.buffer.getText(),
        isNot(contains('x')),
      );
    });

    test('a shell stays responsive while an earlier command wrapper closes',
        () async {
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeShellSession shell = _FakeShellSession();
      final _FakeShellSession nextCommand = _FakeShellSession();
      addTearDown(first.dispose);
      addTearDown(shell.dispose);
      addTearDown(nextCommand.dispose);
      final _Harness harness = _harness();
      final _FakeInteractiveClient nextCommandClient = _FakeInteractiveClient(
        commandSession: nextCommand,
      );

      await harness.controller.openCommand(
        _FakeInteractiveClient(commandSession: first),
        'tmux attach-session',
      );
      unawaited(harness.controller.closeForNavigation());
      await pumpEventQueue();

      await harness.controller.openShell(
        _FakeInteractiveClient(session: shell),
      );
      expect(harness.status, StreamingTerminalStatus.streaming);

      final Future<StreamingTerminalOpenOutcome> opening =
          harness.controller.openCommand(
        nextCommandClient,
        'tmux attach-session',
      );
      await pumpEventQueue();
      expect(nextCommandClient.commandOpens, 0);

      first.completeDone();
      await opening.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('next command did not open'),
      );
      expect(nextCommandClient.commandOpens, 1);
    });

    test('lifecycle close is immediate while the next command awaits cleanup',
        () async {
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeShellSession second = _FakeShellSession();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final _Harness harness = _harness();
      final _FakeInteractiveClient secondClient = _FakeInteractiveClient(
        commandSession: second,
      );

      await harness.controller.openCommand(
        _FakeInteractiveClient(commandSession: first),
        'tmux attach-session',
      );

      harness.controller.handleAppLifecycle(AppLifecycleState.hidden);
      expect(harness.status, StreamingTerminalStatus.closed);
      expect(first.closed, isTrue);

      final Future<StreamingTerminalOpenOutcome> opening =
          harness.controller.openCommand(
        secondClient,
        'tmux attach-session',
      );
      await pumpEventQueue();
      expect(secondClient.commandOpens, 0);

      first.completeDone();
      await opening.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('next command did not open'),
      );
      expect(secondClient.commandOpens, 1);
    });

    test('foreground close swallows local teardown errors and recovers',
        () async {
      final _FakeShellSession first = _FakeShellSession(
        cancelError: StateError('cancel failed'),
        closeError: StateError('close failed'),
        completeDoneOnClose: false,
      );
      final _FakeShellSession second = _FakeShellSession();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final _Harness harness = _harness();

      await harness.controller.openCommand(
        _FakeInteractiveClient(commandSession: first),
        'tmux attach-session',
      );
      final Future<StreamingTerminalCloseOutcome> closing =
          harness.controller.closeForNavigation();
      await pumpEventQueue();
      expect(first.outputCancelled, isTrue);
      expect(first.closed, isTrue);

      first.completeDone();
      expect(
        await closing,
        StreamingTerminalCloseOutcome.completed,
      );
      await harness.controller.openShell(
        _FakeInteractiveClient(session: second),
      );
      expect(harness.status, StreamingTerminalStatus.streaming);
    });

    test('teardown failures do not block close or a later open', () async {
      final _FakeShellSession first = _FakeShellSession(
        cancelError: StateError('cancel failed'),
        closeError: StateError('close failed'),
      );
      final _FakeShellSession second = _FakeShellSession();
      addTearDown(second.dispose);
      final _Harness harness = _harness(first);

      await harness.controller
          .openShell(_FakeInteractiveClient(session: first));
      await expectLater(harness.controller.disposeSession(), completes);

      expect(first.outputCancelled, isTrue);
      expect(first.closed, isTrue);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: second),
      );
      expect(harness.status, StreamingTerminalStatus.streaming);
      harness.controller.terminal.textInput('x');
      expect(String.fromCharCodes(second.writes.single), 'x');
    });

    test('late done from an old session cannot tear down the new session',
        () async {
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeShellSession second = _FakeShellSession();
      addTearDown(second.dispose);
      final _Harness harness = _harness(first);

      await harness.controller
          .openShell(_FakeInteractiveClient(session: first));
      await harness.controller.openShell(
        _FakeInteractiveClient(session: second),
      );
      first.completeDone();
      await pumpEventQueue();

      expect(harness.status, StreamingTerminalStatus.streaming);
      expect(second.closed, isFalse);
      harness.controller.terminal.textInput('n');
      expect(String.fromCharCodes(second.writes.single), 'n');
    });

    test('last concurrent open wins and closes a late orphan session',
        () async {
      final Completer<SshShellSession> firstCompleter =
          Completer<SshShellSession>();
      final Completer<SshShellSession> secondCompleter =
          Completer<SshShellSession>();
      final _FakeShellSession firstSession = _FakeShellSession();
      final _FakeShellSession secondSession = _FakeShellSession();
      addTearDown(secondSession.dispose);
      final _Harness harness = _harness();

      final Future<StreamingTerminalOpenOutcome> firstOpen =
          harness.controller.openShell(
        _FakeInteractiveClient(openCompleter: firstCompleter),
      );
      await pumpEventQueue();
      final Terminal firstEngine = harness.controller.terminal;

      final Future<StreamingTerminalOpenOutcome> secondOpen =
          harness.controller.openShell(
        _FakeInteractiveClient(openCompleter: secondCompleter),
      );
      await pumpEventQueue();
      final Terminal secondEngine = harness.controller.terminal;
      expect(secondEngine, isNot(same(firstEngine)));

      secondCompleter.complete(secondSession);
      await secondOpen.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('second open did not complete'),
      );
      expect(harness.status, StreamingTerminalStatus.streaming);
      expect(harness.controller.terminal, same(secondEngine));

      firstCompleter.complete(firstSession);
      await firstOpen.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw StateError('first open did not complete'),
      );

      expect(firstSession.closed, isTrue);
      expect(secondSession.closed, isFalse);
      expect(harness.status, StreamingTerminalStatus.streaming);
      expect(harness.controller.terminal, same(secondEngine));

      await harness.controller.disposeSession();
      await secondSession.dispose();
    });

    test('maps a ptyOpenFailed open error to a sanitized failure state',
        () async {
      final _Harness harness = _harness();

      await harness.controller.openShell(
        _FakeInteractiveClient(
          openError: const SshInteractiveException(
            SshInteractiveFailureKind.ptyOpenFailed,
          ),
        ),
      );

      final StreamingTerminalState state = harness.state;
      expect(state.status, StreamingTerminalStatus.failure);
      expect(state.failureKind, SshInteractiveFailureKind.ptyOpenFailed);
      // Only the enum name is ever exposed; no host or payload leaks.
      expect(state.toString(), contains('ptyOpenFailed'));
      expect(state.toString(), isNot(contains('10.0.2.2')));
    });

    test('maps an output stream error to a readFailed failure state', () async {
      final _FakeShellSession session = _FakeShellSession();
      final _Harness harness = _harness(session);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: session),
      );
      session.emitError(StateError('read failed'));
      await pumpEventQueue();

      final StreamingTerminalState state = harness.state;
      expect(state.status, StreamingTerminalStatus.failure);
      expect(state.failureKind, SshInteractiveFailureKind.readFailed);
      // The failing stream is torn down.
      expect(session.closed, isTrue);
    });

    test(
        'closes the session and reports closed on paused, detached and hidden '
        'lifecycle states', () async {
      for (final AppLifecycleState lifecycle in <AppLifecycleState>[
        AppLifecycleState.paused,
        AppLifecycleState.detached,
        AppLifecycleState.hidden,
      ]) {
        final _FakeShellSession session = _FakeShellSession();
        final _Harness harness = _harness(session);

        await harness.controller.openShell(
          _FakeInteractiveClient(session: session),
        );
        expect(harness.status, StreamingTerminalStatus.streaming);

        harness.controller.handleAppLifecycle(lifecycle);
        await pumpEventQueue();

        expect(session.closed, isTrue, reason: '$lifecycle must close');
        // Backgrounding must also drop the visible status out of `streaming`,
        // otherwise the UI keeps showing a live stream after teardown.
        expect(
          harness.status,
          StreamingTerminalStatus.closed,
          reason: '$lifecycle must report closed',
        );
      }
    });

    test('keeps streaming on resumed and inactive lifecycle states', () async {
      for (final AppLifecycleState lifecycle in <AppLifecycleState>[
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
      ]) {
        final _FakeShellSession session = _FakeShellSession();
        final _Harness harness = _harness(session);

        await harness.controller.openShell(
          _FakeInteractiveClient(session: session),
        );
        expect(harness.status, StreamingTerminalStatus.streaming);

        harness.controller.handleAppLifecycle(lifecycle);
        await pumpEventQueue();

        // Neither state tears the session down nor moves the status away from
        // `streaming`; only backgrounding closes.
        expect(
          session.closed,
          isFalse,
          reason: '$lifecycle must not close',
        );
        expect(
          harness.status,
          StreamingTerminalStatus.streaming,
          reason: '$lifecycle must stay streaming',
        );
      }
    });

    test(
        'keeps a pane Live session and engine through granted background '
        'continuity, then explicitly closes it once', () async {
      final _FakeShellSession session = _FakeShellSession(
        completeDoneOnClose: false,
      );
      addTearDown(session.dispose);
      final _Harness harness = _harness();

      final StreamingTerminalOpenOutcome opened =
          await harness.controller.openCommand(
        _FakeInteractiveClient(commandSession: session),
        'tmux attach-session',
      );
      final Terminal terminal = harness.controller.terminal;
      final int generation = harness.state.generation;

      expect(opened.kind, StreamingTerminalOpenOutcomeKind.opened);
      expect(harness.state.sessionMode, StreamingTerminalSessionMode.paneLive);

      for (final AppLifecycleState lifecycle in <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.resumed,
      ]) {
        harness.controller.handleLifecycle(
          lifecycle,
          keepPaneLiveAlive: true,
        );
      }
      await pumpEventQueue();

      expect(session.closed, isFalse);
      expect(harness.controller.terminal, same(terminal));
      expect(harness.state.generation, generation);
      session.emit(<int>[0x6f, 0x6b]);
      await pumpEventQueue();
      expect(terminal.buffer.getText(), contains('ok'));
      terminal.textInput('x');
      expect(String.fromCharCodes(session.writes.single), 'x');

      final Future<StreamingTerminalCloseOutcome> firstClose =
          harness.controller.closeExplicitly();
      final Future<StreamingTerminalCloseOutcome> secondClose =
          harness.controller.closeExplicitly();
      expect(firstClose, same(secondClose));
      expect(session.closed, isTrue);
      session.completeDone();
      expect(await firstClose, StreamingTerminalCloseOutcome.completed);
      expect(harness.state.interruption?.kind,
          StreamingTerminalInterruptionKind.explicitClose);
    });

    test('new lifecycle API keeps inactive but closes foreground-only modes',
        () async {
      final _FakeShellSession shell = _FakeShellSession();
      final _Harness shellHarness = _harness(shell);
      await shellHarness.controller.openShell(
        _FakeInteractiveClient(session: shell),
      );

      shellHarness.controller.handleLifecycle(
        AppLifecycleState.inactive,
        keepPaneLiveAlive: true,
      );
      expect(shell.closed, isFalse);

      shellHarness.controller.handleLifecycle(
        AppLifecycleState.hidden,
        keepPaneLiveAlive: true,
      );
      await pumpEventQueue();
      expect(shell.closed, isTrue);
      expect(shellHarness.state.interruption?.kind,
          StreamingTerminalInterruptionKind.lifecycleBackground);

      final _FakeShellSession pane = _FakeShellSession();
      final _Harness paneHarness = _harness(pane);
      await paneHarness.controller.openCommand(
        _FakeInteractiveClient(commandSession: pane),
        'tmux attach-session',
      );
      paneHarness.controller.handleLifecycle(
        AppLifecycleState.inactive,
        keepPaneLiveAlive: false,
      );
      expect(pane.closed, isFalse);
      paneHarness.controller.handleLifecycle(
        AppLifecycleState.hidden,
        keepPaneLiveAlive: false,
      );
      await pumpEventQueue();

      expect(pane.closed, isTrue);
      expect(paneHarness.status, StreamingTerminalStatus.closed);
    });

    test('reports recoverable sanitized outcomes for open, read, and done '
        'failures', () async {
      final _Harness openingHarness = _harness();
      final StreamingTerminalOpenOutcome opening =
          await openingHarness.controller.openShell(
        _FakeInteractiveClient(
          openError: const SshInteractiveException(
            SshInteractiveFailureKind.ptyRejected,
          ),
        ),
      );

      expect(opening.kind, StreamingTerminalOpenOutcomeKind.failed);
      expect(opening.failureKind, SshInteractiveFailureKind.ptyRejected);
      expect(opening.isRecoverable, isTrue);
      expect(opening.toString(), isNot(contains('10.0.2.2')));
      expect(openingHarness.state.interruption?.kind,
          StreamingTerminalInterruptionKind.openFailed);

      final _FakeShellSession readSession = _FakeShellSession();
      final _Harness readHarness = _harness(readSession);
      await readHarness.controller.openShell(
        _FakeInteractiveClient(session: readSession),
      );
      readSession.emitError(StateError('secret terminal payload'));
      await pumpEventQueue();

      expect(readHarness.state.interruption?.kind,
          StreamingTerminalInterruptionKind.outputFailed);
      expect(readHarness.state.interruption?.isRecoverable, isTrue);
      expect(readHarness.state.toString(), isNot(contains('secret')));

      final _FakeShellSession doneSession = _FakeShellSession();
      final _Harness doneHarness = _harness(doneSession);
      await doneHarness.controller.openShell(
        _FakeInteractiveClient(session: doneSession),
      );
      doneSession.completeDoneError(StateError('secret done payload'));
      await pumpEventQueue();

      expect(doneHarness.state.status, StreamingTerminalStatus.failure);
      expect(doneHarness.state.interruption?.kind,
          StreamingTerminalInterruptionKind.sessionFailed);
      expect(doneHarness.state.interruption?.isRecoverable, isTrue);
      expect(doneHarness.state.toString(), isNot(contains('secret')));
    });

    test('a concurrent explicit close and replacement open cannot publish an '
        'old completion', () async {
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeShellSession second = _FakeShellSession();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final _Harness harness = _harness();

      await harness.controller.openShell(
        _FakeInteractiveClient(session: first),
      );
      final int firstGeneration = harness.state.generation;
      final Future<StreamingTerminalCloseOutcome> closing =
          harness.controller.closeExplicitly();
      final StreamingTerminalOpenOutcome replacement =
          await harness.controller.openShell(
        _FakeInteractiveClient(session: second),
      );
      final Terminal replacementTerminal = harness.controller.terminal;

      expect(replacement.kind, StreamingTerminalOpenOutcomeKind.opened);
      expect(harness.state.generation, greaterThan(firstGeneration));
      first.completeDoneError(StateError('old done payload'));
      await pumpEventQueue();

      expect(harness.status, StreamingTerminalStatus.streaming);
      expect(harness.controller.terminal, same(replacementTerminal));
      second.emit(<int>[0x6e]);
      await pumpEventQueue();
      expect(replacementTerminal.buffer.getText(), contains('n'));
      expect(await closing, StreamingTerminalCloseOutcome.completed);
    });
  });

  // These pin the guard to the real provider path: the engine the controller
  // hands to the renderer, fed through the session output listener that carries
  // remote bytes. A bare `Terminal` fails every one of them.
  group('StreamingTerminalController guarded engine', () {
    test('exposes a guarded engine as the current terminal', () {
      final _Harness harness = _harness();

      expect(harness.controller.terminal, isA<GuardedStreamingTerminal>());
    });

    test('replaces the engine with a guarded one on every open', () async {
      final _FakeShellSession session = _FakeShellSession();
      final _Harness harness = _harness(session);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: session),
      );

      expect(harness.controller.terminal, isA<GuardedStreamingTerminal>());
    });

    test('never relays a remote-driven resize outward to the PTY', () {
      fakeAsync((FakeAsync async) {
        final _FakeShellSession session = _FakeShellSession();
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);

        unawaited(
          controller.openShell(_FakeInteractiveClient(session: session)),
        );
        async.flushMicrotasks();
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        final int viewWidth = controller.terminal.viewWidth;
        final int viewHeight = controller.terminal.viewHeight;

        // `CSI 8 ; rows ; cols t` is a hostile host asking for an
        // attacker-sized grid. It must reach neither the local buffer nor the
        // remote PTY.
        session.emit('\x1b[8;100000;100000t'.codeUnits);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 150));

        expect(session.resizes, isEmpty);
        expect(controller.terminal.viewWidth, viewWidth);
        expect(controller.terminal.viewHeight, viewHeight);

        // A grid the buffer would apply without complaint, and the only one of
        // the two that pins the local-buffer half of the claim. The oversized
        // request above cannot: its buffer resize throws inside
        // `Terminal.write`, which the guard contains, so the view geometry
        // survives it even with the drop removed — asserting on it alone would
        // pass for the wrong reason. This one is applied if it is ever let
        // through, so it fails when the drop goes away.
        session.emit('\x1b[8;50;200t'.codeUnits);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 150));

        expect(controller.terminal.viewWidth, viewWidth);
        expect(controller.terminal.viewHeight, viewHeight);
        expect(
          container.read(streamingTerminalProvider).status,
          StreamingTerminalStatus.streaming,
        );

        unawaited(controller.disposeSession());
        async.flushMicrotasks();
        container.dispose();
        async.flushMicrotasks();
      });
    });

    test('drops a resize raised during a remote write, then accepts the '
        'renderer resize that follows it', () {
      fakeAsync((FakeAsync async) {
        final _FakeShellSession session = _FakeShellSession();
        final ProviderContainer container = ProviderContainer();
        final StreamingTerminalController controller =
            container.read(streamingTerminalProvider.notifier);

        unawaited(
          controller.openShell(_FakeInteractiveClient(session: session)),
        );
        async.flushMicrotasks();

        final Terminal terminal = controller.terminal;
        bool notified = false;
        void resizeOnFirstNotification() {
          if (notified) {
            return;
          }
          notified = true;
          terminal.resize(100, 30);
        }

        terminal.addListener(resizeOnFirstNotification);

        // The listener runs inside `Terminal.write`, so this resize is
        // indistinguishable from a remote-injected one and is dropped.
        session.emit('hi'.codeUnits);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 150));

        expect(notified, isTrue);
        expect(session.resizes, isEmpty);

        // The write has returned, so the remote-origin window is closed and the
        // renderer's own post-layout resize still reaches the PTY. A leaked
        // flag would freeze the remote geometry for the rest of the session.
        terminal.removeListener(resizeOnFirstNotification);
        terminal.resize(100, 30);
        async.elapse(const Duration(milliseconds: 150));

        expect(session.resizes, <(int, int)>[(100, 30)]);

        unawaited(controller.disposeSession());
        async.flushMicrotasks();
        container.dispose();
        async.flushMicrotasks();
      });
    });

    test('keeps rendering after a malformed escape sequence', () async {
      final _FakeShellSession session = _FakeShellSession();
      final _Harness harness = _harness(session);

      await harness.controller.openShell(
        _FakeInteractiveClient(session: session),
      );

      // `CSI 38 m` without its colour-mode argument throws inside the parser.
      // Unguarded, the throw escapes the output listener and skips the repaint
      // that `Terminal.write` performs after parsing.
      session.emit('\x1b[38m'.codeUnits);
      await pumpEventQueue();
      session.emit('still alive'.codeUnits);
      await pumpEventQueue();

      expect(harness.status, StreamingTerminalStatus.streaming);
      expect(
        harness.controller.terminal.buffer.getText(),
        contains('still alive'),
      );
    });
  });
}

// Bundles a container with its controller and reads state through the
// container, mirroring how widgets observe the provider.
final class _Harness {
  _Harness(this.container, this.controller);

  final ProviderContainer container;
  final StreamingTerminalController controller;

  StreamingTerminalState get state => container.read(streamingTerminalProvider);

  StreamingTerminalStatus get status => state.status;
}

_Harness _harness([_FakeShellSession? session]) {
  final ProviderContainer container = ProviderContainer();
  final StreamingTerminalController controller =
      container.read(streamingTerminalProvider.notifier);
  // Register the container teardown last so it runs first (LIFO): the output
  // subscription is cancelled before the fake stream is closed.
  if (session != null) {
    addTearDown(session.dispose);
  }
  addTearDown(container.dispose);

  return _Harness(container, controller);
}

final class _FakeInteractiveClient implements SshInteractiveClient {
  _FakeInteractiveClient({
    this.session,
    this.commandSession,
    this.openError,
    this.openCompleter,
    this.commandOpenCompleter,
  });

  final SshShellSession? session;
  final SshShellSession? commandSession;
  final Object? openError;
  final Completer<SshShellSession>? openCompleter;
  final Completer<SshShellSession>? commandOpenCompleter;
  int commandOpens = 0;

  @override
  Future<SshShellSession> openShell({
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    final Completer<SshShellSession>? completer = openCompleter;
    if (completer != null) {
      return completer.future;
    }

    final Object? error = openError;
    if (error != null) {
      return Future<SshShellSession>.error(error);
    }

    final SshShellSession? current = session;
    if (current == null) {
      return Future<SshShellSession>.error(
        StateError('no fake session configured'),
      );
    }

    return Future<SshShellSession>.value(current);
  }

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    commandOpens += 1;
    final Completer<SshShellSession>? completer = commandOpenCompleter;
    if (completer != null) {
      return completer.future;
    }

    final Object? error = openError;
    if (error != null) {
      return Future<SshShellSession>.error(error);
    }

    final SshShellSession? current = commandSession ?? session;
    if (current == null) {
      return Future<SshShellSession>.error(
        StateError('no fake command session configured'),
      );
    }

    return Future<SshShellSession>.value(current);
  }
}

final class _FakeShellSession implements SshShellSession {
  _FakeShellSession({
    this.cancelError,
    this.closeError,
    this.completeDoneOnClose = true,
  }) {
    _outputController.onCancel = () async {
      outputCancelled = true;
      final Object? error = cancelError;
      if (error != null) {
        throw error;
      }
    };
  }

  final StreamController<Uint8List> _outputController =
      StreamController<Uint8List>();
  final Completer<void> _doneCompleter = Completer<void>();
  final Object? cancelError;
  final Object? closeError;
  final bool completeDoneOnClose;
  final List<Uint8List> writes = <Uint8List>[];
  final List<(int, int)> resizes = <(int, int)>[];
  bool closed = false;
  bool outputCancelled = false;

  void emit(List<int> bytes) {
    if (_outputController.isClosed) {
      return;
    }
    _outputController.add(Uint8List.fromList(bytes));
  }

  void emitError(Object error) {
    if (_outputController.isClosed) {
      return;
    }
    _outputController.addError(error);
  }

  Future<void> closeOutput() async {
    if (!_outputController.isClosed) {
      await _outputController.close();
    }
  }

  void completeDone() {
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  void completeDoneError(Object error) {
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.completeError(error);
    }
  }

  // Cleans up the controller after a test if teardown left it open.
  Future<void> dispose() async {
    if (!_outputController.isClosed) {
      await _outputController.close();
    }
  }

  @override
  Stream<Uint8List> get output => _outputController.stream;

  @override
  void write(Uint8List data) {
    writes.add(data);
  }

  @override
  void resize(int cols, int rows) {
    resizes.add((cols, rows));
  }

  @override
  Future<void> get done => _doneCompleter.future;

  // Mirrors a real session close without closing the output stream, so tests
  // can still probe that the subscription (not the stream) was torn down.
  @override
  Future<void> close() async {
    closed = true;
    if (completeDoneOnClose) {
      completeDone();
    }
    final Object? error = closeError;
    if (error != null) {
      throw error;
    }
  }
}
