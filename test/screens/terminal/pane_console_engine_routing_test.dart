import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/screens/terminal/tmux_workspace_screen.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';

void main() {
  group('TmuxWorkspaceScreen pane console routing', () {
    testWidgets(
      'classic engine opens the polled pane console for the tapped pane',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
            _consoleCaptureCommand('%1'): _output(stdout: 'console line\n'),
          },
        );

        await _pumpWorkspace(
          tester,
          client,
          engine: TerminalEngine.classicCapture,
          interactiveClient: _FailFastInteractiveClient(),
          profileReference: 'connection-test',
        );

        await tester.tap(find.byTooltip('Open pane console').first);
        await tester.pumpAndSettle();

        expect(find.byType(PaneConsoleScreen), findsOneWidget);
        expect(find.byType(StreamingConsoleScreen), findsNothing);
        final PaneConsoleScreen console = tester.widget<PaneConsoleScreen>(
          find.byType(PaneConsoleScreen),
        );
        expect(console.display.sessionLabel, 'main');
        expect(console.profileReference, 'connection-test');

        await _teardown(tester);
      },
    );

    testWidgets(
      'live-stream engine opens the streaming console for the tapped pane',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          },
        );

        await _pumpWorkspace(tester, client, engine: TerminalEngine.liveStream);

        await tester.tap(find.byTooltip('Open pane console').first);
        await tester.pumpAndSettle();

        expect(find.byType(StreamingConsoleScreen), findsOneWidget);
        expect(find.byType(PaneConsoleScreen), findsNothing);
        // The workspace test has no opaque connection reference, so its legacy
        // Live route must fail closed instead of opening a fallback shell.
        expect(find.text('Terminal unavailable'), findsOneWidget);

        await _teardown(tester);
      },
    );

    testWidgets(
      'live default routes the tapped pane to the streaming attach console',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          },
        );

        // The InMemory double hardcodes classic; passing liveStream explicitly
        // stands in for the persisted Live default introduced in Wave 1. A
        // connected client drives the real tmux-attach open so the streaming
        // route is exercised end to end.
        await _pumpWorkspace(
          tester,
          client,
          engine: TerminalEngine.liveStream,
          interactiveClient: _FailFastInteractiveClient(),
          profileReference: 'connection-test',
        );

        await tester.tap(find.byTooltip('Open pane console').first);
        await tester.pumpAndSettle();

        expect(find.byType(StreamingConsoleScreen), findsOneWidget);
        expect(find.byType(PaneConsoleScreen), findsNothing);
        final StreamingConsoleScreen console = tester
            .widget<StreamingConsoleScreen>(
              find.byType(StreamingConsoleScreen),
            );
        expect(console.openMode, StreamingConsoleOpenMode.tmuxAttach);
        // The route carries the tapped pane's identity and session for attach.
        expect(console.paneTarget?.paneId, '%1');
        expect(console.paneTarget?.sessionId, r'$0');
        expect(console.paneTarget?.sessionName, 'main');
        expect(console.paneTarget?.display.sessionLabel, 'main');
        expect(console.paneTarget?.profileReference, 'connection-test');

        await _teardown(tester);
      },
    );

    testWidgets(
      'the plain SSH console button is disabled without an interactive client',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          },
        );

        // _pumpWorkspace wires a null interactive client, so the button is
        // present but disabled (no shell to open).
        await _pumpWorkspace(
          tester,
          client,
          engine: TerminalEngine.classicCapture,
        );

        final Finder button = find.widgetWithIcon(IconButton, Icons.terminal);
        expect(button, findsOneWidget);
        expect(tester.widget<IconButton>(button).onPressed, isNull);
        // The refresh action is untouched.
        expect(find.byTooltip('Refresh workspace'), findsOneWidget);
      },
    );

    testWidgets(
      'pending settings gate then route Capture without Live fallback',
      (WidgetTester tester) async {
        final _GatedTerminalSettingsRepository repository =
            _GatedTerminalSettingsRepository();
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
            _consoleCaptureCommand('%1'): _output(stdout: 'console line\n'),
          },
        );

        await _pumpGatedWorkspace(tester, client, repository);
        _expectPaneOpenEnabled(tester, isEnabled: false);
        await tester.tap(find.byTooltip('Open pane console').first);
        await tester.pump();
        expect(find.byType(PaneConsoleScreen), findsNothing);
        expect(find.byType(StreamingConsoleScreen), findsNothing);

        repository.initial.complete(
          TerminalSettings.defaults().copyWith(
            engine: TerminalEngine.classicCapture,
          ),
        );
        await tester.pumpAndSettle();
        _expectPaneOpenEnabled(tester, isEnabled: true);
        await tester.tap(find.byTooltip('Open pane console').first);
        await tester.pumpAndSettle();

        expect(find.byType(PaneConsoleScreen), findsOneWidget);
        expect(find.byType(StreamingConsoleScreen), findsNothing);
        await _teardown(tester);
      },
    );

    testWidgets('pending settings gate then route Live for the exact pane', (
      WidgetTester tester,
    ) async {
      final _GatedTerminalSettingsRepository repository =
          _GatedTerminalSettingsRepository();
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
        },
      );

      await _pumpGatedWorkspace(tester, client, repository);
      _expectPaneOpenEnabled(tester, isEnabled: false);
      repository.initial.complete(
        TerminalSettings.defaults().copyWith(engine: TerminalEngine.liveStream),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open pane console').first);
      await tester.pumpAndSettle();

      final StreamingConsoleScreen console = tester
          .widget<StreamingConsoleScreen>(find.byType(StreamingConsoleScreen));
      expect(console.paneTarget?.sessionId, r'$0');
      expect(console.paneTarget?.paneId, '%1');
      expect(find.byType(PaneConsoleScreen), findsNothing);
      await _teardown(tester);
    });

    testWidgets(
      'loading and error with stale data keep pane opening disabled',
      (WidgetTester tester) async {
        final _GatedTerminalSettingsRepository repository =
            _GatedTerminalSettingsRepository();
        repository.initial.complete(
          TerminalSettings.defaults().copyWith(
            engine: TerminalEngine.liveStream,
          ),
        );
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          },
        );
        await _pumpWorkspace(
          tester,
          client,
          engine: TerminalEngine.liveStream,
          settingsRepository: repository,
        );
        _expectPaneOpenEnabled(tester, isEnabled: true);

        final Completer<TerminalSettings> refresh = repository.enqueueLoad();
        final ProviderContainer container = ProviderScope.containerOf(
          tester.element(find.byType(TmuxWorkspaceScreen)),
        );
        container.invalidate(terminalSettingsProvider);
        await tester.pump();
        await tester.pump();
        _expectPaneOpenEnabled(tester, isEnabled: false);

        refresh.completeError(StateError('raw settings failure'));
        await tester.pump();
        await tester.pump();
        _expectPaneOpenEnabled(tester, isEnabled: false);
        expect(find.textContaining('raw settings failure'), findsNothing);
        expect(find.byType(PaneConsoleScreen), findsNothing);
        expect(find.byType(StreamingConsoleScreen), findsNothing);
        await _teardown(tester);
      },
    );
  });
}

Future<void> _pumpWorkspace(
  WidgetTester tester,
  _FakeSshExecClient client, {
  required TerminalEngine engine,
  SshInteractiveClient? interactiveClient,
  TerminalSettingsRepository? settingsRepository,
  String? profileReference,
}) async {
  final SshInteractiveClient? activeClient = interactiveClient;
  final String? reference = profileReference;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) => client),
        if (activeClient != null && reference != null)
          activeConnectionProvider.overrideWithBuild((
            Ref ref,
            ActiveConnectionController controller,
          ) {
            return ActiveConnectionState.connected(
              profileId: reference,
              profileLabel: 'Test connection',
              execClient: client,
              interactiveClient: activeClient,
            );
          }),
        // A non-null client is not enough for pane Live: production routing
        // also requires an opaque active profile reference.
        activeInteractiveClientProvider.overrideWith(
          (Ref ref) => interactiveClient,
        ),
        terminalSettingsRepositoryProvider.overrideWith(
          (Ref ref) =>
              settingsRepository ??
              InMemoryTerminalSettingsRepository(initialEngine: engine),
        ),
        quickCommandRepositoryProvider.overrideWith(
          (Ref ref) => InMemoryQuickCommandRepository(),
        ),
      ],
      child: const MaterialApp(home: TmuxWorkspaceScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpGatedWorkspace(
  WidgetTester tester,
  _FakeSshExecClient client,
  _GatedTerminalSettingsRepository repository,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) => client),
        activeInteractiveClientProvider.overrideWith((Ref ref) => null),
        terminalSettingsRepositoryProvider.overrideWith(
          (Ref ref) => repository,
        ),
        quickCommandRepositoryProvider.overrideWith(
          (Ref ref) => InMemoryQuickCommandRepository(),
        ),
      ],
      child: const MaterialApp(home: TmuxWorkspaceScreen()),
    ),
  );
  for (int i = 0; i < 12; i += 1) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(TmuxWorkspaceScreen), findsOneWidget);
  expect(find.byTooltip('Open pane console'), findsWidgets);
}

void _expectPaneOpenEnabled(WidgetTester tester, {required bool isEnabled}) {
  final Iterable<IconButton> buttons = tester.widgetList<IconButton>(
    find.widgetWithIcon(IconButton, Icons.open_in_new_outlined),
  );
  expect(buttons, isNotEmpty);
  expect(
    buttons.every(
      (IconButton button) => (button.onPressed != null) == isEnabled,
    ),
    isTrue,
  );
}

// Replaces the tree so a pushed console disposes its poll timer / session before
// the leak checker runs.
Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

SshExecOutput _output({
  int? exitCode = 0,
  required String stdout,
  String stderr = '',
}) {
  return SshExecOutput(exitCode: exitCode, stdout: stdout, stderr: stderr);
}

String _workspaceOutput() {
  return 'main\t\$0\t1\t@1\twork\t1\t2\t1\t%1\t1\t120\t32\n'
      'main\t\$0\t1\t@1\twork\t1\t2\t2\t%2\t0\t120\t32\n';
}

String _consoleCaptureCommand(String paneId) {
  return TmuxCommands.capturePane(
    paneId,
    visibleLineCount: 32,
    lineLimit: TmuxCommands.paneConsoleLineLimit,
  );
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({required this.outputs});

  final Map<String, SshExecOutput> outputs;
  final List<String> outputCommands = <String>[];

  @override
  Future<SshExecChannel> execute(String command) {
    throw UnsupportedError('routing test does not execute input commands');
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
      return _output(exitCode: 1, stdout: '', stderr: 'missing output');
    }

    return output;
  }
}

// The routing test asserts the pushed console, not live streaming, so every
// open fails fast. That keeps the streaming console from wiring a real stream
// (and any resource it would leak) while still proving the attach route mounted.
final class _FailFastInteractiveClient implements SshInteractiveClient {
  @override
  Future<SshShellSession> openShell({SshPtyConfig pty = const SshPtyConfig()}) {
    return Future<SshShellSession>.error(
      const SshInteractiveException(SshInteractiveFailureKind.ptyOpenFailed),
    );
  }

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return Future<SshShellSession>.error(
      const SshInteractiveException(SshInteractiveFailureKind.ptyOpenFailed),
    );
  }
}

final class _GatedTerminalSettingsRepository
    implements TerminalSettingsRepository {
  _GatedTerminalSettingsRepository()
    : initial = Completer<TerminalSettings>(),
      _delegate = InMemoryTerminalSettingsRepository() {
    _loads.add(initial);
  }

  final Completer<TerminalSettings> initial;
  final InMemoryTerminalSettingsRepository _delegate;
  final List<Completer<TerminalSettings>> _loads =
      <Completer<TerminalSettings>>[];
  int _loadIndex = 0;

  Completer<TerminalSettings> enqueueLoad() {
    final Completer<TerminalSettings> completer = Completer<TerminalSettings>();
    _loads.add(completer);
    return completer;
  }

  @override
  Future<TerminalSettings> loadSettings() {
    final Completer<TerminalSettings> completer = _loads[_loadIndex];
    _loadIndex += 1;
    return completer.future;
  }

  @override
  Future<TerminalInputMode> loadInputMode() => _delegate.loadInputMode();

  @override
  Future<void> saveCaptureLines(int captureLines) {
    return _delegate.saveCaptureLines(captureLines);
  }

  @override
  Future<void> saveEngine(TerminalEngine engine) {
    return _delegate.saveEngine(engine);
  }

  @override
  Future<void> saveLivePaneFocus(bool enabled) {
    return _delegate.saveLivePaneFocus(enabled);
  }

  @override
  Future<void> saveLivePaneFit(bool enabled) {
    return _delegate.saveLivePaneFit(enabled);
  }

  @override
  Future<void> saveKeepScreenOn(bool enabled) {
    return _delegate.saveKeepScreenOn(enabled);
  }

  @override
  Future<void> saveFontSize(TerminalFontSizePreset preset) {
    return _delegate.saveFontSize(preset);
  }

  @override
  Future<void> saveInputMode(TerminalInputMode mode) {
    return _delegate.saveInputMode(mode);
  }

  @override
  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset) {
    return _delegate.saveRefreshRate(preset);
  }
}
