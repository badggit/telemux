import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_workspace_service.dart';

void main() {
  group('TmuxWorkspaceService', () {
    test('discovers a full tmux tree through SshExecClient output execution',
        () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(
            stdout: _fullTreeOutput(),
          ),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(
        client: client,
        timeout: const Duration(seconds: 5),
      );

      final TmuxWorkspaceDiscoveryResult result =
          await service.discoverWorkspace();

      final TmuxWorkspaceDiscoverySuccess success =
          result as TmuxWorkspaceDiscoverySuccess;
      expect(success.succeeded, isTrue);
      expect(success.sessions, hasLength(1));
      expect(success.sessions.single.name, 'main');
      expect(success.sessions.single.windows.single.panes, hasLength(2));
      expect(success.sessions.single.windows.single.panes.first.id, '%1');
      expect(client.commands, <String>[TmuxCommands.listAllPanes()]);
      expect(client.timeouts, <Duration>[const Duration(seconds: 5)]);
    });

    test('returns an empty workspace when tmux list output is empty', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: ''),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxWorkspaceDiscoveryResult result =
          await service.discoverWorkspace();

      final TmuxWorkspaceDiscoverySuccess success =
          result as TmuxWorkspaceDiscoverySuccess;
      expect(success.sessions, isEmpty);
    });

    test('non-zero workspace discovery failures are sanitized', () async {
      const String sensitiveOutput = 'secret pane output from tmux';
      final String command = TmuxCommands.listAllPanes();
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          command: _output(
            exitCode: 1,
            stdout: sensitiveOutput,
            stderr: 'stderr leaked path /Users/example',
          ),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxWorkspaceDiscoveryResult result =
          await service.discoverWorkspace();

      final TmuxWorkspaceDiscoveryFailure failure =
          result as TmuxWorkspaceDiscoveryFailure;
      expect(failure.failure.kind, TmuxWorkspaceFailureKind.nonZeroExit);
      expect(failure.failure.exitCode, 1);
      _expectSafeFailure(failure.failure, command, sensitiveOutput);
    });

    test('parser ignores invalid full-tree rows while keeping valid rows',
        () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(
            stdout: 'malformed row\n${_fullTreeOutput()}bad\trow\n',
          ),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxWorkspaceDiscoveryResult result =
          await service.discoverWorkspace();

      final TmuxWorkspaceDiscoverySuccess success =
          result as TmuxWorkspaceDiscoverySuccess;
      expect(success.sessions, hasLength(1));
      expect(success.sessions.single.windows.single.panes, hasLength(2));
    });

    test('captures pane content through SshExecClient output execution',
        () async {
      final String command = TmuxCommands.capturePane(
        '%1',
        visibleLineCount: 32,
      );
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          command: _output(stdout: 'plain \x1B[31mred\x1B[0m\nnext\n'),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxPaneCaptureResult result = await service.capturePane(
        '%1',
        visibleLineCount: 32,
      );

      final TmuxPaneCaptureSuccess success = result as TmuxPaneCaptureSuccess;
      expect(success.succeeded, isTrue);
      expect(success.content.hasAnsiCodes, isTrue);
      expect(success.content.lines, <String>['plain red', 'next']);
      expect(client.commands, <String>[command]);
    });

    test('falls back to plain capture when ANSI capture fails', () async {
      final String ansiCommand = TmuxCommands.capturePane(
        '%1',
        visibleLineCount: 32,
      );
      final String plainCommand = TmuxCommands.capturePane(
        '%1',
        escapeSequences: false,
        visibleLineCount: 32,
      );
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          ansiCommand: _output(
            exitCode: 1,
            stdout: 'secret styled output',
            stderr: 'stderr leaked /home/me',
          ),
          plainCommand: _output(stdout: 'plain fallback\n'),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxPaneCaptureResult result = await service.capturePane(
        '%1',
        visibleLineCount: 32,
      );

      final TmuxPaneCaptureSuccess success = result as TmuxPaneCaptureSuccess;
      expect(success.content.lines, <String>['plain fallback']);
      expect(success.content.hasAnsiCodes, isFalse);
      expect(client.commands, <String>[ansiCommand, plainCommand]);
    });

    test('keeps only the last configured capture lines in state', () async {
      final String stdout = List<String>.generate(105, (int index) {
        return 'line-$index';
      }).join('\n');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.capturePane('%1'): _output(stdout: stdout),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxPaneCaptureResult result = await service.capturePane('%1');

      final TmuxPaneCaptureSuccess success = result as TmuxPaneCaptureSuccess;
      expect(
        success.content.lines,
        hasLength(TmuxCommands.paneCaptureLineLimit),
      );
      expect(success.content.lines.first, 'line-5');
      expect(success.content.lines.last, 'line-104');
      expect(success.content.rawText.split('\n'), isNot(contains('line-4')));
    });

    test('captures console content with explicit line and byte budgets',
        () async {
      final String stdout = List<String>.generate(1005, (int index) {
        return 'line-$index';
      }).join('\n');
      final String command = TmuxCommands.capturePane(
        '%1',
        lineLimit: TmuxCommands.paneConsoleLineLimit,
      );
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          command: _output(stdout: stdout),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxPaneCaptureResult result = await service.capturePane(
        '%1',
        lineLimit: TmuxCommands.paneConsoleLineLimit,
        maxStdoutBytes: TmuxWorkspaceService.paneConsoleMaxStdoutBytes,
      );

      final TmuxPaneCaptureSuccess success = result as TmuxPaneCaptureSuccess;
      expect(success.content.lines, hasLength(1000));
      expect(success.content.lines.first, 'line-5');
      expect(success.content.lines.last, 'line-1004');
      expect(client.commands, <String>[command]);
      expect(
        client.maxStdoutBytes,
        <int>[TmuxWorkspaceService.paneConsoleMaxStdoutBytes],
      );
    });

    test('captures dense ANSI and huge single lines within parser bounds',
        () async {
      final String hugeLine = List<String>.filled(4096, 'x').join();
      final String stdout = <String>[
        hugeLine,
        for (int index = 0; index < 1004; index += 1)
          '\x1B[31mansi-$index\x1B[0m',
      ].join('\n');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.capturePane(
            '%1',
            lineLimit: TmuxCommands.paneConsoleLineLimit,
          ): _output(stdout: stdout),
        },
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxPaneCaptureResult result = await service.capturePane(
        '%1',
        lineLimit: TmuxCommands.paneConsoleLineLimit,
        maxStdoutBytes: TmuxWorkspaceService.paneConsoleMaxStdoutBytes,
      );

      final TmuxPaneCaptureSuccess success = result as TmuxPaneCaptureSuccess;
      expect(success.content.lines, hasLength(1000));
      expect(success.content.lines.first, 'ansi-4');
      expect(success.content.lines.last, 'ansi-1003');
      expect(success.content.hasAnsiCodes, isTrue);
      expect(success.content.plainText, isNot(contains('\x1B[31m')));
    });

    test('invalid pane targets do not execute commands', () async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: const <String, SshExecOutput>{},
      );
      final TmuxWorkspaceService service = TmuxWorkspaceService(client: client);

      final TmuxPaneCaptureResult result = await service.capturePane(' ');

      final TmuxPaneCaptureFailure failure = result as TmuxPaneCaptureFailure;
      expect(failure.failure.kind, TmuxWorkspaceFailureKind.invalidPaneTarget);
      expect(client.commands, isEmpty);
      _expectSafeFailure(failure.failure, '%secret-pane', 'terminal output');
    });
  });

  group('maxStdoutBytesForCaptureLines', () {
    test('keeps the 1 MiB default at the baseline line count', () {
      expect(
        TmuxWorkspaceService.maxStdoutBytesForCaptureLines(1000),
        TmuxWorkspaceService.paneConsoleMaxStdoutBytes,
      );
    });

    test('scales linearly above the baseline', () {
      expect(
        TmuxWorkspaceService.maxStdoutBytesForCaptureLines(5000),
        TmuxWorkspaceService.paneConsoleMaxStdoutBytes * 5,
      );
    });

    test('floors smaller presets at the default', () {
      expect(
        TmuxWorkspaceService.maxStdoutBytesForCaptureLines(500),
        TmuxWorkspaceService.paneConsoleMaxStdoutBytes,
      );
    });
  });
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({
    required this.outputs,
  });

  final Map<String, SshExecOutput> outputs;
  final List<String> commands = <String>[];
  final List<Duration> timeouts = <Duration>[];
  final List<int> maxStdoutBytes = <int>[];

  @override
  Future<SshExecChannel> execute(String command) {
    throw UnimplementedError();
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) async {
    commands.add(command);
    timeouts.add(timeout);
    this.maxStdoutBytes.add(maxStdoutBytes);

    final SshExecOutput? output = outputs[command];
    if (output == null) {
      throw StateError('unexpected command $command leaked output');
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

String _fullTreeOutput() {
  return 'main\t\$0\t1\t@1\tshell\t1\t2\t0\t%1\t1\t120\t32\n'
      'main\t\$0\t1\t@1\tshell\t1\t2\t1\t%2\t0\t120\t32\n';
}

void _expectSafeFailure(
  TmuxWorkspaceFailure failure,
  String command,
  String output,
) {
  final String message = failure.toString();

  expect(message, isNot(contains(command)));
  expect(message, isNot(contains(output)));
  expect(message, isNot(contains('%secret-pane')));
  expect(message, isNot(contains('/Users/example')));
  expect(message, isNot(contains('leaked')));
  expect(message, isNot(contains('stderr')));
  expect(message, isNot(contains('stdout')));
}
