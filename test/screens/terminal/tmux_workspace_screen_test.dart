import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/capture_viewport_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/screens/terminal/tmux_workspace_screen.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/widgets/terminal/pane_capture_view.dart';
import 'package:telemux/widgets/terminal/terminal_console_keys_bar.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';
import 'package:telemux/widgets/tmux/session_tree.dart';

void main() {
  group('TmuxWorkspaceScreen', () {
    testWidgets('shows disconnected state by default', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceAuthenticationProvider.overrideWith(
              (Ref ref) => _FakeDeviceAuthentication(),
            ),
          ],
          child: const MaterialApp(
            home: AppPrivacyGate(child: TmuxWorkspaceScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No active SSH session'), findsOneWidget);
      _expectNoOverviewInputSurface();
    });

    testWidgets('auto-loads to empty workspace with injected SSH client', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: ''),
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
              return client;
            }),
            deviceAuthenticationProvider.overrideWith(
              (Ref ref) => _FakeDeviceAuthentication(),
            ),
          ],
          child: const MaterialApp(
            home: AppPrivacyGate(child: TmuxWorkspaceScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Workspace not loaded'), findsNothing);
      expect(find.text('No tmux sessions'), findsOneWidget);
      _expectNoOverviewInputSurface();
      expect(client.outputCommands, <String>[TmuxCommands.listAllPanes()]);
      expect(client.execCommands, isEmpty);
    });

    testWidgets('ready overview is preview-only with safe pane labels', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'preview one\n'),
        },
      );

      await _pumpWorkspace(tester, client);
      await _waitForAutoLoad(tester);

      expect(find.byType(SessionTree), findsOneWidget);
      expect(find.byType(PaneCaptureView), findsOneWidget);
      expect(find.text('main (0)'), findsOneWidget);
      expect(find.text('1: work'), findsOneWidget);
      expect(find.text('Pane 1'), findsOneWidget);
      expect(find.text('Pane 2'), findsOneWidget);
      expect(find.text('120x32'), findsNWidgets(2));
      expect(find.text('120 x 32'), findsNothing);
      expect(find.textContaining('%1'), findsNothing);
      _expectNoOverviewInputSurface();
      expect(client.execCommands, isEmpty);
    });

    testWidgets('pane tap selects pane and captures preview', (
      WidgetTester tester,
    ) async {
      final String captureCommand = _captureCommand('%2');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'first preview\n'),
          captureCommand: _output(stdout: 'preview line\n'),
        },
      );

      await _pumpWorkspace(tester, client);
      await _waitForAutoLoad(tester);

      await tester.tap(find.widgetWithText(ListTile, 'Pane 2'));
      await tester.pump();
      await tester.pump();

      expect(find.text('preview line'), findsOneWidget);
      expect(client.outputCommands, <String>[
        TmuxCommands.listAllPanes(),
        _captureCommand('%1'),
        captureCommand,
      ]);
      expect(client.execCommands, isEmpty);
    });

    testWidgets(
      'pending settings disable only pane opening while preview and SSH remain',
      (WidgetTester tester) async {
        final String captureCommand = _captureCommand('%2');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, SshExecOutput>{
            TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
            _captureCommand('%1'): _output(stdout: 'first pending\n'),
            captureCommand: _output(stdout: 'pending preview\n'),
          },
        );
        final _PendingTerminalSettingsRepository repository =
            _PendingTerminalSettingsRepository();

        await _pumpWorkspace(
          tester,
          client,
          settingsRepository: repository,
          interactiveClient: _FailFastInteractiveClient(),
        );
        await _waitForWorkspaceReadyWithoutSettling(tester);

        final Iterable<IconButton> paneButtons = tester.widgetList<IconButton>(
          find.widgetWithIcon(IconButton, Icons.open_in_new_outlined),
        );
        expect(paneButtons, isNotEmpty);
        expect(
          paneButtons.every((IconButton button) => button.onPressed == null),
          isTrue,
        );
        final IconButton shellButton = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.terminal),
        );
        expect(shellButton.onPressed, isNotNull);

        await tester.tap(find.widgetWithText(ListTile, 'Pane 2'));
        await tester.pump();
        await tester.pump();

        expect(find.text('pending preview'), findsOneWidget);
        expect(client.outputCommands, <String>[
          TmuxCommands.listAllPanes(),
          _captureCommand('%1'),
          captureCommand,
        ]);
      },
    );

    testWidgets('refresh pane preview uses capture only', (
      WidgetTester tester,
    ) async {
      final String captureCommand = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          captureCommand: _output(stdout: 'selected preview\n'),
        },
      );

      await _pumpWorkspace(tester, client);
      await _waitForAutoLoad(tester);

      await tester.tap(find.byTooltip('Refresh pane preview'));
      await tester.pump();
      await tester.pump();

      expect(find.text('selected preview'), findsOneWidget);
      expect(client.outputCommands, <String>[
        TmuxCommands.listAllPanes(),
        captureCommand,
        captureCommand,
      ]);
      expect(client.execCommands, isEmpty);
      _expectNoOverviewInputSurface();
    });

    testWidgets('capture failure shows generic preview feedback only', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(
            exitCode: 1,
            stdout: 'secret terminal output',
            stderr: 'stderr leaked /home/me',
          ),
        },
      );

      await _pumpWorkspace(tester, client);
      await _waitForAutoLoad(tester);

      await tester.tap(find.byTooltip('Refresh pane preview'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Pane capture unavailable'), findsOneWidget);
      expect(find.textContaining('secret terminal output'), findsNothing);
      expect(find.textContaining('/home/me'), findsNothing);
      expect(find.text('Special key was not sent'), findsNothing);
      expect(find.text('Text was not sent'), findsNothing);
      expect(client.execCommands, isEmpty);
    });

    testWidgets('open console button uses separate callback without capture', (
      WidgetTester tester,
    ) async {
      TmuxPane? openedPane;
      TmuxSession? openedSession;
      TmuxWindow? openedWindow;
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'preview one\n'),
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
              return client;
            }),
            terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
              return InMemoryTerminalSettingsRepository(
                initialEngine: TerminalEngine.classicCapture,
              );
            }),
            deviceAuthenticationProvider.overrideWith(
              (Ref ref) => _FakeDeviceAuthentication(),
            ),
          ],
          child: MaterialApp(
            home: AppPrivacyGate(
              child: TmuxWorkspaceScreen(
                onOpenPaneConsole:
                    (
                      BuildContext context,
                      TmuxSession session,
                      TmuxWindow window,
                      TmuxPane pane,
                    ) {
                      openedSession = session;
                      openedWindow = window;
                      openedPane = pane;
                    },
              ),
            ),
          ),
        ),
      );
      await _waitForAutoLoad(tester);

      await tester.tap(find.byTooltip('Open pane console').last);
      await tester.pump();

      expect(openedSession?.id, '\$0');
      expect(openedWindow?.id, '@1');
      expect(openedPane?.id, '%2');
      expect(client.outputCommands, <String>[
        TmuxCommands.listAllPanes(),
        _captureCommand('%1'),
      ]);
      expect(client.execCommands, isEmpty);
    });

    testWidgets('pending settings also gate the injected console opener', (
      WidgetTester tester,
    ) async {
      bool openerCalled = false;
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'preview one\n'),
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) => client),
            terminalSettingsRepositoryProvider.overrideWith(
              (Ref ref) => _PendingTerminalSettingsRepository(),
            ),
            deviceAuthenticationProvider.overrideWith(
              (Ref ref) => _FakeDeviceAuthentication(),
            ),
          ],
          child: MaterialApp(
            home: AppPrivacyGate(
              child: TmuxWorkspaceScreen(
                onOpenPaneConsole:
                    (
                      BuildContext context,
                      TmuxSession session,
                      TmuxWindow window,
                      TmuxPane pane,
                    ) {
                      openerCalled = true;
                    },
              ),
            ),
          ),
        ),
      );
      await _waitForWorkspaceReadyWithoutSettling(tester);

      final IconButton openButton = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.open_in_new_outlined).first,
      );
      expect(openButton.onPressed, isNull);
      await tester.tap(
        find.byTooltip('Open pane console').first,
        warnIfMissed: false,
      );
      await tester.pump();

      expect(openerCalled, isFalse);
    });

    testWidgets('open console button pushes pane console in classic mode', (
      WidgetTester tester,
    ) async {
      final String consoleCaptureCommand = _consoleCaptureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'preview one\n'),
          consoleCaptureCommand: _output(stdout: 'console line\n'),
        },
      );

      await _pumpWorkspace(tester, client);
      await _waitForAutoLoad(tester);

      await tester.tap(find.byTooltip('Open pane console').first);
      await tester.pumpAndSettle();

      expect(find.byType(PaneConsoleScreen), findsOneWidget);
      expect(find.byType(TerminalConsoleKeysBar), findsOneWidget);
      expect(find.text('console line'), findsOneWidget);
      // The console breadcrumb moved from the app bar into the info menu, so
      // verify the selected pane's labels were forwarded to the console.
      final PaneConsoleScreen console = tester.widget<PaneConsoleScreen>(
        find.byType(PaneConsoleScreen),
      );
      expect(console.display.paneLabel, 'Pane 1');
      expect(console.display.sessionLabel, 'main');
      expect(console.display.windowLabel, 'Window 1: work');
      expect(find.text('Console view is not available yet'), findsNothing);
      expect(find.textContaining('%1'), findsNothing);
      expect(client.outputCommands, <String>[
        TmuxCommands.listAllPanes(),
        _captureCommand('%1'),
        consoleCaptureCommand,
      ]);
      expect(client.execCommands, isEmpty);
    });

    testWidgets('auto-loads and auto-captures the selected pane preview', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, SshExecOutput>{
          TmuxCommands.listAllPanes(): _output(stdout: _workspaceOutput()),
          _captureCommand('%1'): _output(stdout: 'auto preview\n'),
        },
      );

      await _pumpWorkspace(tester, client);
      await _waitForAutoLoad(tester);

      expect(find.text('auto preview'), findsOneWidget);
      expect(client.outputCommands, <String>[
        TmuxCommands.listAllPanes(),
        _captureCommand('%1'),
      ]);
      expect(client.execCommands, isEmpty);
    });
  });
}

Future<void> _pumpWorkspace(
  WidgetTester tester,
  _FakeSshExecClient client, {
  TerminalSettingsRepository? settingsRepository,
  SshInteractiveClient? interactiveClient,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
          return client;
        }),
        terminalSettingsRepositoryProvider.overrideWith(
          (Ref ref) =>
              settingsRepository ??
              InMemoryTerminalSettingsRepository(
                initialEngine: TerminalEngine.classicCapture,
              ),
        ),
        if (interactiveClient != null)
          activeInteractiveClientProvider.overrideWith(
            (Ref ref) => interactiveClient,
          ),
        deviceAuthenticationProvider.overrideWith(
          (Ref ref) => _FakeDeviceAuthentication(),
        ),
        captureViewportLeaseServiceProvider.overrideWithValue(
          _FakeCaptureViewportLeaseService(),
        ),
      ],
      child: const MaterialApp(
        home: AppPrivacyGate(child: TmuxWorkspaceScreen()),
      ),
    ),
  );
}

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  @override
  Future<DeviceAuthenticationResult> authenticate({required String reason}) {
    return Future<DeviceAuthenticationResult>.value(
      DeviceAuthenticationResult.authenticated,
    );
  }

  @override
  Future<DeviceFingerprintEnrollmentResult> checkFingerprintEnrollment() {
    return Future<DeviceFingerprintEnrollmentResult>.value(
      DeviceFingerprintEnrollmentResult.enrolled,
    );
  }
}

final class _FakeCaptureViewportLeaseService
    implements CaptureViewportLeaseService {
  @override
  Future<CaptureViewportLease> acquire(
    CaptureViewportTarget target,
    int cols,
    int rows,
  ) async {
    return _FakeCaptureViewportLease();
  }
}

final class _FakeCaptureViewportLease implements CaptureViewportLease {
  @override
  Future<void> release() async {}

  @override
  void resize(int cols, int rows) {}
}

Future<void> _waitForWorkspaceReadyWithoutSettling(WidgetTester tester) async {
  for (int i = 0; i < 12; i += 1) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(SessionTree), findsOneWidget);
}

// Settles the first-open auto-load (post-frame refreshWorkspace) that the
// screen now triggers on mount, replacing the old manual Refresh tap.
Future<void> _waitForAutoLoad(WidgetTester tester) async {
  await tester.pumpAndSettle();
}

void _expectNoOverviewInputSurface() {
  expect(find.text('CTRL'), findsNothing);
  expect(find.text('ESC'), findsNothing);
  expect(find.byTooltip('Send text'), findsNothing);
  expect(find.byType(TextField), findsNothing);
  expect(find.byType(AlertDialog), findsNothing);
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({required this.outputs});

  final Map<String, SshExecOutput> outputs;
  final List<String> outputCommands = <String>[];
  final List<String> execCommands = <String>[];

  @override
  Future<SshExecChannel> execute(String command) {
    execCommands.add(command);
    throw UnsupportedError(
      'workspace overview does not execute input commands',
    );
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

final class _FailFastInteractiveClient implements SshInteractiveClient {
  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return Future<SshShellSession>.error(
      const SshInteractiveException(SshInteractiveFailureKind.ptyOpenFailed),
    );
  }

  @override
  Future<SshShellSession> openShell({SshPtyConfig pty = const SshPtyConfig()}) {
    return Future<SshShellSession>.error(
      const SshInteractiveException(SshInteractiveFailureKind.ptyOpenFailed),
    );
  }
}

final class _PendingTerminalSettingsRepository
    implements TerminalSettingsRepository {
  _PendingTerminalSettingsRepository()
    : _delegate = InMemoryTerminalSettingsRepository();

  final InMemoryTerminalSettingsRepository _delegate;
  final Completer<TerminalSettings> _load = Completer<TerminalSettings>();

  @override
  Future<TerminalSettings> loadSettings() => _load.future;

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

String _captureCommand(String paneId) {
  return TmuxCommands.capturePane(
    paneId,
    escapeSequences: false,
    visibleLineCount: 32,
  );
}

String _consoleCaptureCommand(String paneId) {
  return TmuxCommands.capturePane(
    paneId,
    visibleLineCount: 32,
    lineLimit: TmuxCommands.paneConsoleLineLimit,
  );
}
