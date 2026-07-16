import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_live_history_controller.dart';

void main() {
  group('TmuxLiveHistoryController', () {
    test(
      'enters and scrolls a stable pane, coalesces drag, then exits at tail',
      () async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
            _scrollUpCommand(1),
            _scrollUpCommand(2),
            _scrollDownCommand(4),
            _cancelHistoryCommand(),
          ],
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%3|0'),
            _successOutput(),
            Completer<SshExecOutput>().future,
            _successOutput(),
            _successOutput(),
            _successOutput(),
          ],
        );
        final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
          client: client,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 4,
          currentRouteGeneration: () => 4,
        );

        await controller.handleVerticalDrag(16, 16);

        expect(client.commands, hasLength(2));

        final Completer<SshExecOutput> firstScroll = Completer<SshExecOutput>();
        client.outputs[0] = firstScroll.future;
        final Future<void> firstDrag = controller.handleVerticalDrag(16, 16);
        await pumpEventQueue();
        final Future<void> continuedDrag = controller.handleVerticalDrag(
          32,
          16,
        );
        firstScroll.complete(_successOutput());
        await Future.wait<void>(<Future<void>>[firstDrag, continuedDrag]);

        expect(client.maximumInFlight, 1);
        expect(
          client.commands.where(
            (String command) => command.contains('scroll-up'),
          ),
          hasLength(3),
        );
        expect(client.commands.last, contains('-N 2 scroll-up'));

        await controller.handleVerticalDrag(-64, 16);

        expect(
          client.commands[client.commands.length - 2],
          contains('-N 4 scroll-down'),
        );
        expect(
          client.commands.last,
          contains("tmux send-keys -t '%3' -X cancel"),
        );
        expect(
          client.commands.join('\n'),
          isNot(contains('set-option -g mouse')),
        );
        expect(client.remainingExpectedCommands, isZero);
        await controller.dispose();
      },
    );

    test('preserves user-owned copy mode at the live tail', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        expectedCommands: <String>[
          _historyQueryCommand(),
          _scrollUpCommand(1),
          _scrollDownCommand(1),
        ],
        outputs: <Future<SshExecOutput>>[
          _successOutput(r'$0|%3|1'),
          _successOutput(),
          _successOutput(),
        ],
      );
      final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
        client: client,
        sessionId: r'$0',
        paneId: '%3',
        routeGeneration: 4,
        currentRouteGeneration: () => 4,
      );

      await controller.handleVerticalDrag(16, 16);
      await controller.handleVerticalDrag(-16, 16);
      await controller.jumpToBottom();
      await controller.dispose();

      expect(client.remainingExpectedCommands, isZero);
      expect(client.commands.join('\n'), isNot(contains(' -X cancel')));
    });

    test('accumulates sub-line drags and caps a long swipe', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <Future<SshExecOutput>>[
          _successOutput(r'$0|%3|0'),
          _successOutput(),
          _successOutput(),
          _successOutput(),
        ],
      );
      final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
        client: client,
        sessionId: r'$0',
        paneId: '%3',
        routeGeneration: 4,
        currentRouteGeneration: () => 4,
      );

      await controller.handleVerticalDrag(7, 16);
      expect(client.commands, isEmpty);

      await controller.handleVerticalDrag(9, 16);
      expect(client.commands.last, contains('-N 1 scroll-up'));

      await controller.handleVerticalDrag(10000, 16);
      expect(
        client.commands.last,
        contains(
          '-N ${TmuxLiveHistoryController.maxLineOperationsPerRequest} scroll-up',
        ),
      );
      await controller.dispose();
    });

    test(
      'publishes only generic failures for missing, moved, and exec failures',
      () async {
        const String sensitivePane = '%999-sensitive-pane';
        const String sensitiveStderr = 'raw tmux stderr /private/terminal';
        final Completer<SshExecOutput> executeError =
            Completer<SshExecOutput>();
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%999-sensitive-pane|0'),
            _successOutput(r'$9|%3|0'),
            executeError.future,
          ],
        );
        final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
          client: client,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 4,
          currentRouteGeneration: () => 4,
        );

        final Future<TmuxLiveHistoryFailureKind> missingFailure =
            controller.failures.first;
        await controller.handleVerticalDrag(16, 16);
        expect(await missingFailure, TmuxLiveHistoryFailureKind.unavailable);
        expect(controller.failure, TmuxLiveHistoryFailureKind.unavailable);
        expect(controller.failure.toString(), isNot(contains(sensitivePane)));
        expect(controller.failure.toString(), isNot(contains(sensitiveStderr)));
        expect(client.commands, hasLength(1));

        final Future<TmuxLiveHistoryFailureKind> movedFailure =
            controller.failures.first;
        await controller.handleVerticalDrag(16, 16);
        expect(await movedFailure, TmuxLiveHistoryFailureKind.unavailable);
        expect(controller.failure.toString(), isNot(contains(r'$9')));
        expect(client.commands, hasLength(2));

        final Future<TmuxLiveHistoryFailureKind> execFailure =
            controller.failures.first;
        final Future<void> failedDrag = controller.handleVerticalDrag(16, 16);
        await pumpEventQueue();
        executeError.completeError(StateError(sensitiveStderr));
        await failedDrag;
        expect(await execFailure, TmuxLiveHistoryFailureKind.unavailable);
        expect(controller.failure.toString(), isNot(contains(sensitiveStderr)));
        expect(client.commands, hasLength(3));
        await controller.dispose();
      },
    );

    test(
      'stale route completion reports generically and cannot cancel replacement',
      () async {
        var currentGeneration = 4;
        final Completer<SshExecOutput> enterCopyMode =
            Completer<SshExecOutput>();
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%3|0'),
            enterCopyMode.future,
          ],
        );
        final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
          client: client,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 4,
          currentRouteGeneration: () => currentGeneration,
        );

        final Future<TmuxLiveHistoryFailureKind> failure =
            controller.failures.first;
        final Future<void> drag = controller.handleVerticalDrag(16, 16);
        await pumpEventQueue();
        currentGeneration = 5;
        enterCopyMode.complete(_successOutput());
        await drag;
        await controller.dispose();

        expect(await failure, TmuxLiveHistoryFailureKind.unavailable);
        expect(client.commands, hasLength(2));
        expect(client.commands.last, isNot(contains('cancel')));
      },
    );

    test(
      'a retired route cannot cancel replacement history on the same pane',
      () async {
        var currentGeneration = 4;
        final _FakeSshExecClient retiredClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
          ],
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%3|0'),
            _successOutput(),
          ],
        );
        final _FakeSshExecClient replacementClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _scrollUpCommand(1),
          ],
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%3|1'),
            _successOutput(),
          ],
        );
        final TmuxLiveHistoryController retired = TmuxLiveHistoryController(
          client: retiredClient,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 4,
          currentRouteGeneration: () => currentGeneration,
        );

        await retired.handleVerticalDrag(16, 16);
        currentGeneration = 5;
        final TmuxLiveHistoryController replacement = TmuxLiveHistoryController(
          client: replacementClient,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 5,
          currentRouteGeneration: () => currentGeneration,
        );

        await replacement.handleVerticalDrag(16, 16);
        await retired.dispose();

        expect(retiredClient.commands, hasLength(2));
        expect(retiredClient.remainingExpectedCommands, isZero);
        expect(retiredClient.commands.join('\n'), isNot(contains('cancel')));
        expect(replacement.isAwayFromTail, isFalse);

        await replacement.dispose();

        expect(replacementClient.remainingExpectedCommands, isZero);
        expect(
          replacementClient.commands.join('\n'),
          isNot(contains('cancel')),
        );
      },
    );

    test('normal disposal releases only TeleMux-owned copy mode', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        expectedCommands: <String>[
          _historyQueryCommand(),
          _enterHistoryCommand(1),
          _cancelHistoryCommand(),
        ],
        outputs: <Future<SshExecOutput>>[
          _successOutput(r'$0|%3|0'),
          _successOutput(),
          _successOutput(),
        ],
      );
      final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
        client: client,
        sessionId: r'$0',
        paneId: '%3',
        routeGeneration: 4,
        currentRouteGeneration: () => 4,
      );

      await controller.handleVerticalDrag(16, 16);
      await controller.dispose();

      expect(client.remainingExpectedCommands, isZero);
    });

    test(
      'downward drags open history and a serialized jump returns owned mode to tail',
      () async {
        final Completer<SshExecOutput> inFlightScroll =
            Completer<SshExecOutput>();
        final _FakeSshExecClient client = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
            _scrollUpCommand(1),
            _cancelHistoryCommand(),
          ],
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%3|0'),
            _successOutput(),
            inFlightScroll.future,
            _successOutput(),
          ],
        );
        final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
          client: client,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 4,
          currentRouteGeneration: () => 4,
        );

        await controller.handleVerticalDrag(16, 16);
        expect(controller.isAwayFromTail, isTrue);
        expect(client.commands.last, contains('scroll-up'));

        final Future<void> drag = controller.handleVerticalDrag(16, 16);
        await pumpEventQueue();
        final Future<void> firstJump = controller.jumpToBottom();
        final Future<void> repeatedJump = controller.jumpToBottom();
        inFlightScroll.complete(_successOutput());
        await Future.wait<void>(<Future<void>>[drag, firstJump, repeatedJump]);

        expect(client.maximumInFlight, 1);
        expect(
          client.commands.where((String command) => command.contains('cancel')),
          hasLength(1),
        );
        expect(controller.isAwayFromTail, isFalse);
        expect(client.remainingExpectedCommands, isZero);
        await controller.dispose();
      },
    );

    test(
      'a failed owned jump keeps the history position and reports generically',
      () async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
            _cancelHistoryCommand(),
            _scrollUpCommand(1),
            _cancelHistoryCommand(),
          ],
          outputs: <Future<SshExecOutput>>[
            _successOutput(r'$0|%3|0'),
            _successOutput(),
            Future<SshExecOutput>.value(
              SshExecOutput(exitCode: 1, stdout: '', stderr: 'private details'),
            ),
            _successOutput(),
            _successOutput(),
          ],
        );
        final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
          client: client,
          sessionId: r'$0',
          paneId: '%3',
          routeGeneration: 4,
          currentRouteGeneration: () => 4,
        );

        await controller.handleVerticalDrag(16, 16);
        final List<TmuxLiveHistoryFailureKind> failures =
            <TmuxLiveHistoryFailureKind>[];
        final StreamSubscription<TmuxLiveHistoryFailureKind> subscription =
            controller.failures.listen(failures.add);
        await controller.jumpToBottom();
        await pumpEventQueue();

        expect(failures, <TmuxLiveHistoryFailureKind>[
          TmuxLiveHistoryFailureKind.unavailable,
        ]);
        expect(controller.isAwayFromTail, isTrue);
        await controller.handleVerticalDrag(16, 16);
        expect(client.commands.last, _scrollUpCommand(1));
        expect(failures, <TmuxLiveHistoryFailureKind>[
          TmuxLiveHistoryFailureKind.unavailable,
        ]);
        await controller.dispose();
        await subscription.cancel();
        expect(client.remainingExpectedCommands, isZero);
      },
    );

    test('a drag during an owned jump cannot reopen copy mode', () async {
      final Completer<SshExecOutput> cancel = Completer<SshExecOutput>();
      final _FakeSshExecClient client = _FakeSshExecClient(
        expectedCommands: <String>[
          _historyQueryCommand(),
          _enterHistoryCommand(1),
          _cancelHistoryCommand(),
        ],
        outputs: <Future<SshExecOutput>>[
          _successOutput(r'$0|%3|0'),
          _successOutput(),
          cancel.future,
        ],
      );
      final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
        client: client,
        sessionId: r'$0',
        paneId: '%3',
        routeGeneration: 4,
        currentRouteGeneration: () => 4,
      );

      await controller.handleVerticalDrag(16, 16);
      final Future<void> jump = controller.jumpToBottom();
      await pumpEventQueue();
      final Future<void> dragDuringJump = controller.handleVerticalDrag(16, 16);

      expect(client.commands, hasLength(3));
      expect(client.commands.last, contains('-X cancel'));
      cancel.complete(_successOutput());
      await Future.wait<void>(<Future<void>>[jump, dragDuringJump]);

      expect(client.commands, hasLength(3));
      expect(controller.isAwayFromTail, isFalse);
      expect(client.remainingExpectedCommands, isZero);
      await controller.dispose();
    });

    test('a failed in-flight drag clears a queued jump for later history input',
        () async {
      final Completer<SshExecOutput> failedScroll =
          Completer<SshExecOutput>();
      final _FakeSshExecClient client = _FakeSshExecClient(
        expectedCommands: <String>[
          _historyQueryCommand(),
          _enterHistoryCommand(1),
          _scrollUpCommand(1),
          _scrollUpCommand(1),
          _cancelHistoryCommand(),
        ],
        outputs: <Future<SshExecOutput>>[
          _successOutput(r'$0|%3|0'),
          _successOutput(),
          failedScroll.future,
          _successOutput(),
          _successOutput(),
        ],
      );
      final TmuxLiveHistoryController controller = TmuxLiveHistoryController(
        client: client,
        sessionId: r'$0',
        paneId: '%3',
        routeGeneration: 4,
        currentRouteGeneration: () => 4,
      );
      final List<TmuxLiveHistoryFailureKind> failures =
          <TmuxLiveHistoryFailureKind>[];
      final StreamSubscription<TmuxLiveHistoryFailureKind> subscription =
          controller.failures.listen(failures.add);

      await controller.handleVerticalDrag(16, 16);
      final Future<void> drag = controller.handleVerticalDrag(16, 16);
      await pumpEventQueue();
      final Future<void> jump = controller.jumpToBottom();
      failedScroll.complete(
        SshExecOutput(exitCode: 1, stdout: '', stderr: 'private details'),
      );
      await Future.wait<void>(<Future<void>>[drag, jump]);
      await pumpEventQueue();

      expect(failures, <TmuxLiveHistoryFailureKind>[
        TmuxLiveHistoryFailureKind.unavailable,
      ]);
      expect(controller.isAwayFromTail, isTrue);

      await controller.handleVerticalDrag(16, 16);
      expect(client.commands, hasLength(4));
      expect(client.commands.last, _scrollUpCommand(1));

      await controller.dispose();
      await subscription.cancel();
      expect(client.remainingExpectedCommands, isZero);
    });

    test('the command script rejects a mismatched tmux command', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        expectedCommands: <String>[_historyQueryCommand()],
        outputs: <Future<SshExecOutput>>[_successOutput(r'$0|%3|0')],
      );

      await expectLater(
        client.executeForOutput(
          'tmux display-message -p',
          timeout: const Duration(seconds: 1),
        ),
        throwsA(isA<StateError>()),
      );
      expect(client.remainingExpectedCommands, 1);
    });
  });
}

Future<SshExecOutput> _successOutput([String stdout = '']) {
  return Future<SshExecOutput>.value(
    SshExecOutput(exitCode: 0, stdout: stdout, stderr: ''),
  );
}

String _historyQueryCommand() {
  return "tmux display-message -p -t '%3' "
      "'#{session_id}|#{pane_id}|#{pane_in_mode}'";
}

String _enterHistoryCommand(int lineCount) {
  return _targetCheckedHistoryCommand(
    expectedMode: 0,
    action: "tmux copy-mode -t '%3' && tmux send-keys -t '%3' "
        '-X -N $lineCount scroll-up',
  );
}

String _scrollUpCommand(int lineCount) {
  return _targetCheckedHistoryCommand(
    expectedMode: 1,
    action: "tmux send-keys -t '%3' -X -N $lineCount scroll-up",
  );
}

String _scrollDownCommand(int lineCount) {
  return _targetCheckedHistoryCommand(
    expectedMode: 1,
    action: "tmux send-keys -t '%3' -X -N $lineCount scroll-down",
  );
}

String _cancelHistoryCommand() {
  return _targetCheckedHistoryCommand(
    expectedMode: 1,
    action: "tmux send-keys -t '%3' -X cancel",
  );
}

String _targetCheckedHistoryCommand({
  required int expectedMode,
  required String action,
}) {
  return "state=\$(tmux display-message -p -t '%3' "
      "'#{session_id}|#{pane_id}|#{pane_in_mode}' 2>/dev/null) || exit 1; "
      "test \"\$state\" = '\$0|%3|$expectedMode' || exit 1; $action";
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({
    required this.outputs,
    Iterable<String>? expectedCommands,
  }) : _expectedCommands = expectedCommands == null
           ? null
           : List<String>.of(expectedCommands);

  final List<Future<SshExecOutput>> outputs;
  final List<String>? _expectedCommands;
  final List<String> commands = <String>[];
  var _inFlight = 0;
  var maximumInFlight = 0;

  int get remainingExpectedCommands => _expectedCommands?.length ?? 0;

  @override
  Future<SshExecChannel> execute(String command) {
    return Future<SshExecChannel>.error(
      UnsupportedError('This controller must use output execution.'),
    );
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    commands.add(command);
    final List<String>? expectedCommands = _expectedCommands;
    if (expectedCommands != null) {
      if (expectedCommands.isEmpty) {
        return Future<SshExecOutput>.error(
          StateError('Unexpected tmux history command.'),
        );
      }
      final String expectedCommand = expectedCommands.first;
      if (command != expectedCommand) {
        return Future<SshExecOutput>.error(
          StateError('Unexpected tmux history command.'),
        );
      }
      expectedCommands.removeAt(0);
    }
    _inFlight += 1;
    if (_inFlight > maximumInFlight) {
      maximumInFlight = _inFlight;
    }
    if (outputs.isEmpty) {
      _inFlight -= 1;
      return Future<SshExecOutput>.error(
        StateError('Unexpected tmux history command.'),
      );
    }
    final Future<SshExecOutput> output = outputs.removeAt(0);
    return output.whenComplete(() {
      _inFlight -= 1;
    });
  }
}
