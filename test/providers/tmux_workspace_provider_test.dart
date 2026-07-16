import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_workspace_service.dart';

void main() {
  group('TmuxWorkspaceController', () {
    test('refreshes workspace and selects active defaults', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);

      await container.read(tmuxWorkspaceProvider.notifier).refreshWorkspace();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.ready);
      expect(state.sessions, hasLength(1));
      expect(state.selectedSessionId, '\$0');
      expect(state.selectedWindowId, '@1');
      expect(state.selectedPaneId, '%1');
      expect(client.outputCommands, <String>[TmuxCommands.listAllPanes()]);
      expect(client.execCommands, isEmpty);
    });

    test('refresh returns empty state for no tmux sessions', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: ''),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);

      await container.read(tmuxWorkspaceProvider.notifier).refreshWorkspace();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.empty);
      expect(state.sessions, isEmpty);
      expect(state.paneContent, isNull);
      expect(client.execCommands, isEmpty);
    });

    test('refresh failure state is sanitized', () async {
      const String sensitiveOutput = 'secret terminal output';
      final String command = TmuxCommands.listAllPanes();
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          command: _output(
            exitCode: 1,
            stdout: sensitiveOutput,
            stderr: 'stderr leaked /Users/example',
          ),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);

      await container.read(tmuxWorkspaceProvider.notifier).refreshWorkspace();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      final TmuxWorkspaceUiFailure? failure = state.failure;
      expect(state.status, TmuxWorkspaceStatus.failure);
      expect(failure, isNotNull);
      expect(failure?.kind, TmuxWorkspaceUiFailureKind.refreshFailed);
      _expectSafeFailure(failure.toString(), command, sensitiveOutput);
    });

    test('in-flight refresh after disconnect does not resurrect workspace',
        () async {
      final _CompletingSshExecClient client = _CompletingSshExecClient(
        outputs: const <String, SshExecOutput>{},
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      final Future<void> refresh = controller.refreshWorkspace();
      expect(
        container.read(tmuxWorkspaceProvider).status,
        TmuxWorkspaceStatus.loading,
      );

      controller.clearOnDisconnect();
      client.complete(
        TmuxCommands.listAllPanes(),
        _output(stdout: _workspaceOutput()),
      );
      await refresh;

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.disconnected);
      expect(state.sessions, isEmpty);
      expect(state.selectedPaneId, isNull);
      expect(state.failure, isNull);
      expect(client.execCommands, isEmpty);
    });

    test('in-flight refresh after client change does not resurrect workspace',
        () async {
      final _CompletingSshExecClient client = _CompletingSshExecClient(
        outputs: const <String, SshExecOutput>{},
      );
      final _ClientHolder holder = _ClientHolder(client);
      final Provider<SshExecClient?> activeClientProvider =
          Provider<SshExecClient?>((Ref ref) {
        return holder.client;
      });
      final ProviderContainer container = ProviderContainer(
        overrides: [
          tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
            return ref.watch(activeClientProvider);
          }),
        ],
      );
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      final Future<void> refresh = controller.refreshWorkspace();
      expect(
        container.read(tmuxWorkspaceProvider).status,
        TmuxWorkspaceStatus.loading,
      );

      holder.client = null;
      container.invalidate(activeClientProvider);
      expect(
        container.read(tmuxWorkspaceProvider).status,
        TmuxWorkspaceStatus.disconnected,
      );
      client.complete(
        TmuxCommands.listAllPanes(),
        _output(stdout: _workspaceOutput()),
      );
      await refresh;

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.disconnected);
      expect(state.sessions, isEmpty);
      expect(state.selectedPaneId, isNull);
      expect(state.failure, isNull);
      expect(client.execCommands, isEmpty);
    });

    test('selection methods clear stale preview content', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'one\n'),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      await controller.captureSelectedPane();
      controller.selectPane('%2');

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.selectedPaneId, '%2');
      expect(state.paneContent, isNull);
      expect(state.failure, isNull);
      expect(client.execCommands, isEmpty);
    });

    test('captures selected pane as a 100-line preview', () async {
      final String captureCommand = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          captureCommand: _output(stdout: _numberedLines(130)),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      await controller.captureSelectedPane();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.ready);
      expect(state.paneContent?.lines, hasLength(100));
      expect(state.paneContent?.lines.first, 'line 30');
      expect(state.paneContent?.lines.last, 'line 129');
      expect(
        client.outputCommands,
        <String>[TmuxCommands.listAllPanes(), captureCommand],
      );
      expect(client.execCommands, isEmpty);
    });

    test('capture failure state is sanitized', () async {
      final String captureCommand = _captureCommand('%1');
      const String sensitiveOutput = 'secret captured terminal output';
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          captureCommand: _output(
            exitCode: 1,
            stdout: sensitiveOutput,
            stderr: 'stderr leaked /home/me',
          ),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      await controller.captureSelectedPane();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      final TmuxWorkspaceUiFailure? failure = state.failure;
      expect(failure?.kind, TmuxWorkspaceUiFailureKind.captureFailed);
      expect(
        failure?.workspaceFailureKind,
        TmuxWorkspaceFailureKind.nonZeroExit,
      );
      expect(state.paneContent, isNull);
      _expectSafeFailure(failure.toString(), captureCommand, sensitiveOutput);
    });

    test('in-flight capture after pane selection does not write stale content',
        () async {
      final _CompletingSshExecClient client = _CompletingSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      final Future<void> capture = controller.captureSelectedPane();
      expect(container.read(tmuxWorkspaceProvider).isCapturing, isTrue);

      controller.selectPane('%2');
      client.complete(
        _captureCommand('%1'),
        _output(stdout: 'old pane content\n'),
      );
      await capture;

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.selectedPaneId, '%2');
      expect(state.isCapturing, isFalse);
      expect(state.paneContent, isNull);
      expect(state.failure, isNull);
      expect(client.execCommands, isEmpty);
    });

    test('in-flight capture after disconnect does not write stale content',
        () async {
      final _CompletingSshExecClient client = _CompletingSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      final Future<void> capture = controller.captureSelectedPane();
      controller.clearOnDisconnect();
      client.complete(
        _captureCommand('%1'),
        _output(stdout: 'old pane content\n'),
      );
      await capture;

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.disconnected);
      expect(state.selectedPaneId, isNull);
      expect(state.paneContent, isNull);
      expect(state.failure, isNull);
      expect(client.execCommands, isEmpty);
    });

    test('in-flight capture after client change does not overwrite state',
        () async {
      final _CompletingSshExecClient firstClient = _CompletingSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
        },
      );
      final _CompletingSshExecClient secondClient = _CompletingSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
        },
      );
      final _ClientHolder holder = _ClientHolder(firstClient);
      final Provider<SshExecClient?> activeClientProvider =
          Provider<SshExecClient?>((Ref ref) {
        return holder.client;
      });
      final ProviderContainer container = ProviderContainer(
        overrides: [
          tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
            return ref.watch(activeClientProvider);
          }),
        ],
      );
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      final Future<void> capture = controller.captureSelectedPane();
      expect(container.read(tmuxWorkspaceProvider).isCapturing, isTrue);

      holder.client = secondClient;
      container.invalidate(activeClientProvider);
      expect(
        container.read(tmuxWorkspaceProvider).status,
        TmuxWorkspaceStatus.idle,
      );

      firstClient.complete(
        _captureCommand('%1'),
        _output(stdout: 'old pane content\n'),
      );
      await capture;

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.idle);
      expect(state.selectedPaneId, isNull);
      expect(state.paneContent, isNull);
      expect(state.failure, isNull);
      expect(firstClient.execCommands, isEmpty);
      expect(secondClient.execCommands, isEmpty);
    });

    test('does not execute commands without an active SSH client', () async {
      final ProviderContainer container = ProviderContainer();
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      await controller.captureSelectedPane();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.disconnected);
      expect(state.sessions, isEmpty);
      expect(state.paneContent, isNull);
    });

    test('clear on disconnect removes workspace and pane content', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'secret line\n'),
        },
      );
      final ProviderContainer container = _container(client);
      addTearDown(container.dispose);
      final TmuxWorkspaceController controller = container.read(
        tmuxWorkspaceProvider.notifier,
      );

      await controller.refreshWorkspace();
      await controller.captureSelectedPane();
      controller.clearOnDisconnect();

      final TmuxWorkspaceState state = container.read(tmuxWorkspaceProvider);
      expect(state.status, TmuxWorkspaceStatus.disconnected);
      expect(state.sessions, isEmpty);
      expect(state.paneContent, isNull);
      expect(state.selectedPaneId, isNull);
      expect(client.execCommands, isEmpty);
    });
  });
}

ProviderContainer _container(SshExecClient client) {
  return ProviderContainer(
    overrides: [
      tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
        return client;
      }),
    ],
  );
}

final class _ClientHolder {
  _ClientHolder(this.client);

  SshExecClient? client;
}

final class _CompletingSshExecClient implements SshExecClient {
  _CompletingSshExecClient({
    required this.outputs,
  });

  final Map<String, SshExecOutput> outputs;
  final Map<String, Completer<SshExecOutput>> _completers =
      <String, Completer<SshExecOutput>>{};
  final List<String> outputCommands = <String>[];
  final List<String> execCommands = <String>[];

  @override
  Future<SshExecChannel> execute(String command) {
    execCommands.add(command);
    throw UnsupportedError(
        'workspace overview does not execute input commands');
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    outputCommands.add(command);

    final SshExecOutput? output = outputs[command];
    if (output != null) {
      return Future<SshExecOutput>.value(output);
    }

    return _completers
        .putIfAbsent(command, () => Completer<SshExecOutput>())
        .future;
  }

  void complete(String command, SshExecOutput output) {
    final Completer<SshExecOutput>? completer = _completers[command];
    if (completer == null) {
      throw StateError('no pending command');
    }

    completer.complete(output);
  }
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({
    required this.outputs,
  });

  final Map<String, SshExecOutput> outputs;
  final List<String> outputCommands = <String>[];
  final List<String> execCommands = <String>[];

  @override
  Future<SshExecChannel> execute(String command) {
    execCommands.add(command);
    throw UnsupportedError(
        'workspace overview does not execute input commands');
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) async {
    outputCommands.add(command);

    final SshExecOutput? output = outputs[command];
    if (output == null) {
      throw StateError('unexpected output command');
    }

    return output;
  }
}

SshExecOutput _output({
  int? exitCode = 0,
  required String stdout,
  String stderr = '',
}) {
  return SshExecOutput(
    exitCode: exitCode,
    stdout: stdout,
    stderr: stderr,
  );
}

String _workspaceOutput() {
  return 'main\t\$0\t1\t@1\tshell\t1\t2\t1\t%1\t1\t120\t32\n'
      'main\t\$0\t1\t@1\tshell\t1\t2\t2\t%2\t0\t120\t32\n';
}

String _numberedLines(int count) {
  return List<String>.generate(count, (int index) {
    return 'line $index';
  }).join('\n');
}

String _captureCommand(String paneId) {
  return TmuxCommands.capturePane(
    paneId,
    escapeSequences: false,
    visibleLineCount: 32,
  );
}

void _expectSafeFailure(
  String message,
  String command,
  String output,
) {
  expect(message, isNot(contains(command)));
  expect(message, isNot(contains(output)));
  expect(message, isNot(contains('/Users/example')));
  expect(message, isNot(contains('/home/me')));
  expect(message, isNot(contains('stderr')));
  expect(message, isNot(contains('stdout')));
  expect(message, isNot(contains('leaked')));
}
