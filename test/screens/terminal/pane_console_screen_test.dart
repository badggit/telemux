import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/capture_viewport_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_workspace_service.dart';
import 'package:telemux/widgets/terminal/pane_terminal_view.dart';
import 'package:telemux/widgets/terminal/terminal_console_keys_bar.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';

void main() {
  group('PaneConsoleScreen', () {
    testWidgets('acquires the viewport lease before the first pane capture', (
      WidgetTester tester,
    ) async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[_output(stdout: 'captured after lease\n')],
        },
      );
      final Completer<CaptureViewportLease> leaseCompleter =
          Completer<CaptureViewportLease>();
      final _FakeCaptureViewportLeaseService leaseService =
          _FakeCaptureViewportLeaseService()..nextLease = leaseCompleter;

      await tester.pumpWidget(_app(client, leaseService: leaseService));
      await _flush(tester);

      expect(client.outputCommands, isEmpty);
      expect(leaseService.acquireTargets, hasLength(1));

      leaseCompleter.complete(_FakeCaptureViewportLease());
      await _flush(tester);

      expect(client.outputCommands, <String>[command]);
      await _disposeScreen(tester);
    });

    testWidgets(
      'background releases the lease and resume acquires before poll',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'first\n'),
              _output(stdout: 'resumed\n'),
            ],
          },
        );
        final _FakeCaptureViewportLeaseService leaseService =
            _FakeCaptureViewportLeaseService();

        await tester.pumpWidget(_app(client, leaseService: leaseService));
        await _flush(tester);
        final _FakeCaptureViewportLease firstLease = leaseService.leases.single;

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await _flush(tester);
        expect(firstLease.releaseCalls, 1);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(2));
        expect(client.outputCommands, <String>[command, command]);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'defers cold Capture I/O until root biometric unlock uses latest viewport',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: 'unlocked\n')],
          },
        );
        final _FakeCaptureViewportLeaseService leaseService =
            _FakeCaptureViewportLeaseService();

        await tester.pumpWidget(
          _app(
            client,
            deviceAuthentication: authentication,
            leaseService: leaseService,
          ),
        );
        await _flush(tester);

        expect(authentication.authenticationCalls, 1);
        expect(leaseService.acquireTargets, isEmpty);
        expect(client.outputCommands, isEmpty);

        _reportViewport(tester, cols: 71, rows: 22);
        _reportViewport(tester, cols: 93, rows: 31);
        await _flush(tester);

        expect(leaseService.acquireTargets, isEmpty);
        expect(client.outputCommands, isEmpty);

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(1));
        expect(leaseService.acquireGrids, <({int cols, int rows})>[
          (cols: 93, rows: 31),
        ]);
        expect(client.outputCommands, <String>[command]);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'holds Capture idle through failed background unlock then resumes once',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> resumedPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'initial\n'),
              _output(stdout: 'reopened\n'),
            ],
          },
        );
        final _FakeCaptureViewportLeaseService leaseService =
            _FakeCaptureViewportLeaseService();

        await tester.pumpWidget(
          _app(
            client,
            deviceAuthentication: authentication,
            leaseService: leaseService,
          ),
        );
        await _flush(tester);
        final _FakeCaptureViewportLease firstLease = leaseService.leases.single;
        final ProviderContainer container = _containerOf(tester);
        final AppLockController lock = container.read(appLockProvider.notifier);

        authentication.nextAuthentication = () => resumedPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await _flush(tester);

        expect(firstLease.releaseCalls, 1);
        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, <String>[command]);

        _reportViewport(tester, cols: 96, rows: 28);
        await tester.pump(const Duration(milliseconds: 600));
        await _flush(tester);
        expect(firstLease.resizeGrids, isEmpty);
        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, <String>[command]);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        lock.handleLifecycle(AppLifecycleState.resumed);
        lock.handleLifecycle(AppLifecycleState.resumed);
        await _flush(tester);

        expect(authentication.authenticationCalls, 2);
        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, <String>[command]);

        resumedPrompt.complete(DeviceAuthenticationResult.cancelled);
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 600));
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, <String>[command]);
        expect(firstLease.resizeGrids, isEmpty);

        authentication.nextAuthentication = null;
        await lock.retry();
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(2));
        expect(leaseService.acquireGrids.last, (cols: 96, rows: 28));
        expect(client.outputCommands, <String>[command, command]);

        lock.handleLifecycle(AppLifecycleState.resumed);
        await _flush(tester);
        expect(leaseService.acquireTargets, hasLength(2));
        expect(client.outputCommands, <String>[command, command]);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'releases a lease that completes after Capture root capability is revoked',
      (WidgetTester tester) async {
        final Completer<CaptureViewportLease> lateLeaseCompleter =
            Completer<CaptureViewportLease>();
        final Completer<DeviceAuthenticationResult> resumedPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: 'must not capture\n')],
          },
        );
        final _FakeCaptureViewportLeaseService leaseService =
            _FakeCaptureViewportLeaseService()..nextLease = lateLeaseCompleter;

        await tester.pumpWidget(
          _app(
            client,
            deviceAuthentication: authentication,
            leaseService: leaseService,
          ),
        );
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, isEmpty);

        authentication.nextAuthentication = () => resumedPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await _flush(tester);

        final _FakeCaptureViewportLease lateLease = _FakeCaptureViewportLease();
        lateLeaseCompleter.complete(lateLease);
        await _flush(tester);

        expect(lateLease.releaseCalls, 1);
        expect(client.outputCommands, isEmpty);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, isEmpty);

        resumedPrompt.complete(DeviceAuthenticationResult.cancelled);
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 600));
        await _flush(tester);

        expect(leaseService.acquireTargets, hasLength(1));
        expect(client.outputCommands, isEmpty);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'background invalidates a pending capture before releasing its lease',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _QueuedCaptureSshExecClient client =
            _QueuedCaptureSshExecClient();
        final _FakeCaptureViewportLeaseService leaseService =
            _FakeCaptureViewportLeaseService();

        await tester.pumpWidget(_app(client, leaseService: leaseService));
        await _flush(tester);
        expect(client.outputCommands, <String>[command]);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await _flush(tester);
        expect(leaseService.leases.single.releaseCalls, 1);

        client.completeCapture(0, _output(stdout: 'stale background\n'));
        await _flush(tester);
        expect(find.text('stale background'), findsNothing);
        await tester.pump(const Duration(milliseconds: 600));
        await _flush(tester);
        expect(client.outputCommands, <String>[command]);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _flush(tester);
        expect(client.outputCommands, <String>[command, command]);

        client.completeCapture(1, _output(stdout: 'fresh foreground\n'));
        await _flush(tester);
        expect(find.text('fresh foreground'), findsOneWidget);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'target changes invalidate a pending capture before the next lease',
      (WidgetTester tester) async {
        final _QueuedCaptureSshExecClient client =
            _QueuedCaptureSshExecClient();
        final _FakeCaptureViewportLeaseService leaseService =
            _FakeCaptureViewportLeaseService();
        final ValueNotifier<String> paneId = ValueNotifier<String>('%1');
        addTearDown(paneId.dispose);

        await tester.pumpWidget(
          _appWithPaneId(client, paneId: paneId, leaseService: leaseService),
        );
        await _flush(tester);
        expect(client.outputCommands, <String>[_captureCommand('%1')]);

        paneId.value = '%2';
        await _flush(tester);
        expect(client.outputCommands, <String>[
          _captureCommand('%1'),
          _captureCommand('%2'),
        ]);

        client.completeCapture(0, _output(stdout: 'stale target\n'));
        await _flush(tester);
        expect(find.text('stale target'), findsNothing);

        client.completeCapture(1, _output(stdout: 'fresh target\n'));
        await _flush(tester);
        expect(find.text('fresh target'), findsOneWidget);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'renders the console keys bar, captures content, and refreshes',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'first\nsecond\n'),
              _output(stdout: 'third\n'),
            ],
          },
        );

        await tester.pumpWidget(_app(client));
        await _flush(tester);

        // The ported keys bar replaces the old input bar.
        expect(find.byType(TerminalConsoleKeysBar), findsOneWidget);
        expect(find.byType(PaneTerminalView), findsOneWidget);
        expect(find.text('first\nsecond'), findsOneWidget);
        expect(client.outputCommands, <String>[command]);
        expect(client.maxStdoutBytes, <int>[
          TmuxWorkspaceService.paneConsoleMaxStdoutBytes,
        ]);

        await tester.tap(find.byTooltip('Refresh console'));
        await _flush(tester);

        expect(find.text('third'), findsOneWidget);
        expect(client.outputCommands, <String>[command, command]);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'tapping ESC streams a fire-and-forget raw key without recapturing',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: 'ready\n')],
          },
        );

        await tester.pumpWidget(_app(client));
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-esc')));
        await _flush(tester);

        // ESC routes through the fire-and-forget raw-key send.
        expect(
          client.execCommands.single,
          TmuxCommands.sendKeys('%1', 'Escape'),
        );
        expect(client.lastExecChannel.stdinClosed, isTrue);
        // Fire-and-forget: no per-keystroke pane recapture.
        expect(client.outputCommands, <String>[command]);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'keeps the keys bar enabled during a background capture (freeze fix)',
      (WidgetTester tester) async {
        final _PendingCaptureSshExecClient client =
            _PendingCaptureSshExecClient();

        await tester.pumpWidget(_app(client));
        // Leave the initial capture in flight so isCapturing stays true; the
        // loading indicator animates, so avoid pumpAndSettle here.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));

        // The bar must stay enabled even while a background capture is pending.
        final TerminalConsoleKeysBar bar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );
        expect(bar.enabled, isTrue);

        await tester.tap(find.byKey(const ValueKey<String>('keys-esc')));
        await tester.pump();

        // The ESC send still fires despite the in-flight capture.
        expect(
          client.execCommands.single,
          TmuxCommands.sendKeys('%1', 'Escape'),
        );

        // Resolve the in-flight capture so its timeout guard timer is cancelled.
        client.completeCapture(_output(stdout: 'done\n'));
        await tester.pumpAndSettle();

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'live toggle switches the persisted mode from direct to protected',
      (WidgetTester tester) async {
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.directKey,
            );
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(_app(client, repository: repository));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('keys-live-toggle')),
        );
        await tester.pumpAndSettle();

        expect(await repository.loadInputMode(), TerminalInputMode.protected);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'live toggle switches the persisted mode from protected to direct',
      (WidgetTester tester) async {
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            );
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(_app(client, repository: repository));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('keys-live-toggle')),
        );
        await tester.pumpAndSettle();

        expect(await repository.loadInputMode(), TerminalInputMode.directKey);

        await _disposeScreen(tester);
      },
    );

    testWidgets('disables the keys bar and blocks sends when disconnected', (
      WidgetTester tester,
    ) async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // A null exec client keeps the pane terminal disconnected.
            tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) => null),
            terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
              return repository;
            }),
            quickCommandRepositoryProvider.overrideWith((Ref ref) {
              return InMemoryQuickCommandRepository();
            }),
            deviceAuthenticationProvider.overrideWith(
              (Ref ref) => _FakeDeviceAuthentication(),
            ),
          ],
          child: const MaterialApp(
            home: AppPrivacyGate(
              child: PaneConsoleScreen(
                paneId: '%1',
                sessionId: r'$0',
                sessionName: 'Session A',
                display: TmuxPaneTerminalDisplay(
                  sessionLabel: 'Session A',
                  windowLabel: 'Window 1',
                  paneLabel: 'Pane 1',
                ),
                visibleLineCount: 32,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      TerminalConsoleKeysBar bar = tester.widget<TerminalConsoleKeysBar>(
        find.byType(TerminalConsoleKeysBar),
      );
      expect(bar.enabled, isFalse);

      // A disabled bar must no-op an ESC tap (no send, no failure banner).
      await tester.tap(
        find.byKey(const ValueKey<String>('keys-esc')),
        warnIfMissed: false,
      );
      await tester.pump();

      bar = tester.widget<TerminalConsoleKeysBar>(
        find.byType(TerminalConsoleKeysBar),
      );
      expect(bar.enabled, isFalse);
      expect(find.text('Special key was not sent'), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets('settings button pushes the terminal settings screen', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _readyClient();

      await tester.pumpWidget(_app(client));
      await tester.pumpAndSettle();

      expect(find.byType(TerminalSettingsScreen), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey<String>('console-settings-button')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TerminalSettingsScreen), findsOneWidget);

      await _disposeScreen(tester);
    });

    testWidgets(
      'switching the engine to live stream in Settings reopens only this pane '
      'with its opaque profile reference',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(
          _app(client, profileReference: 'connection-test'),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await tester.pumpAndSettle();

        // Flip the persisted engine from within the real settings UI.
        await tester.tap(find.text('Live pane'));
        await tester.pumpAndSettle();

        // Returning from settings swaps the classic console for the stream.
        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(find.byType(StreamingConsoleScreen), findsOneWidget);
        expect(find.byType(PaneConsoleScreen), findsNothing);
        expect(find.byType(TerminalSettingsScreen), findsNothing);
        final StreamingConsoleScreen streaming = tester
            .widget<StreamingConsoleScreen>(
              find.byType(StreamingConsoleScreen),
            );
        expect(streaming.openMode, StreamingConsoleOpenMode.tmuxAttach);
        expect(streaming.paneTarget?.paneId, '%1');
        expect(streaming.paneTarget?.profileReference, 'connection-test');

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'returning from settings without an engine change keeps the classic '
      'console',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(_app(client));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await tester.pumpAndSettle();

        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(find.byType(PaneConsoleScreen), findsOneWidget);
        expect(find.byType(StreamingConsoleScreen), findsNothing);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'a no-op settings visit keeps the classic console even when the persisted '
      'engine is already live',
      (WidgetTester tester) async {
        // Simulates the startup-race shape: a classic console is on screen while
        // the persisted engine is already liveStream. Visiting settings and
        // backing out without changing anything must NOT swap the console,
        // because the engine did not change during the visit.
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialEngine: TerminalEngine.liveStream,
            );
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(_app(client, repository: repository));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await tester.pumpAndSettle();

        await tester.pageBack();
        await tester.pumpAndSettle();

        expect(find.byType(PaneConsoleScreen), findsOneWidget);
        expect(find.byType(StreamingConsoleScreen), findsNothing);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'does not expose a direct Live switch and the classic console still '
      'captures and refreshes',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'live-ready\n'),
              _output(stdout: 'after-refresh\n'),
            ],
          },
        );

        await tester.pumpWidget(_app(client));
        await _flush(tester);

        expect(
          find.byKey(const ValueKey<String>('pane-console-mode-toggle')),
          findsNothing,
        );
        expect(find.byTooltip('Switch to live'), findsNothing);
        expect(find.byIcon(Icons.bolt), findsNothing);

        // The classic console still mounts and captured its first snapshot.
        expect(find.byType(PaneConsoleScreen), findsOneWidget);
        expect(find.text('live-ready'), findsOneWidget);
        expect(client.outputCommands, <String>[command]);

        // Refresh remains available without a direct engine-changing action.
        await tester.tap(find.byTooltip('Refresh console'));
        await _flush(tester);

        expect(find.text('after-refresh'), findsOneWidget);
        expect(client.outputCommands, <String>[command, command]);

        await _disposeScreen(tester);
      },
    );

    testWidgets('renders overlaid top chrome controls and drops the app bar', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _readyClient();

      await tester.pumpWidget(_app(client));
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('console-back-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('console-info-menu')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('console-settings-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('console-refresh-button')),
        findsOneWidget,
      );

      await _disposeScreen(tester);
    });

    testWidgets('info menu opens a read-only pane/session/window breadcrumb', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _readyClient();

      await tester.pumpWidget(_app(client));
      await tester.pumpAndSettle();

      // Labels are only visible once the informational popup is opened.
      expect(find.text('Pane 1'), findsNothing);

      await tester.tap(find.byKey(const ValueKey<String>('console-info-menu')));
      await tester.pumpAndSettle();

      expect(find.text('Pane 1'), findsOneWidget);
      expect(find.text('Session A'), findsOneWidget);
      expect(find.text('Window 1'), findsOneWidget);

      await _disposeScreen(tester);
    });

    testWidgets('does not render workspace tree or pane-list controls', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _readyClient();

      await tester.pumpWidget(_app(client));
      await tester.pumpAndSettle();

      expect(find.byType(PaneTerminalView), findsOneWidget);
      expect(find.byType(TerminalConsoleKeysBar), findsOneWidget);
      expect(find.byTooltip('Open pane console'), findsNothing);
      expect(find.byTooltip('Refresh workspace'), findsNothing);
      expect(find.text('Workspace not loaded'), findsNothing);
      expect(find.text('No tmux sessions'), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets(
      'disables refresh while capturing and does not recapture on tap',
      (WidgetTester tester) async {
        final _PendingCaptureSshExecClient client =
            _PendingCaptureSshExecClient();

        await tester.pumpWidget(_app(client));
        // The capture is left in flight so the console stays in the capturing
        // state; the loading indicator animates, so avoid pumpAndSettle.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));

        final IconButton refresh = tester.widget<IconButton>(
          find.byKey(const ValueKey<String>('console-refresh-button')),
        );
        expect(refresh.onPressed, isNull);
        expect(client.outputCallCount, 1);

        await tester.tap(
          find.byKey(const ValueKey<String>('console-refresh-button')),
          warnIfMissed: false,
        );
        await tester.pump();

        // A disabled refresh control must not trigger another capture.
        expect(client.outputCallCount, 1);

        // Resolve the in-flight capture so its timeout guard timer is cancelled.
        client.completeCapture(_output(stdout: 'done\n'));
        await tester.pumpAndSettle();

        await _disposeScreen(tester);
      },
    );

    testWidgets('sanitizes a failed capture', (WidgetTester tester) async {
      const String sensitiveOutput =
          'secret stdout stderr tmux capture-pane /home/me';
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          _captureCommand('%1'): <SshExecOutput>[
            _output(
              exitCode: 1,
              stdout: sensitiveOutput,
              stderr: sensitiveOutput,
            ),
          ],
        },
      );

      await tester.pumpWidget(_app(client));
      await _flush(tester);

      expect(find.text('Terminal output unavailable'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('stdout'), findsNothing);
      expect(find.textContaining('stderr'), findsNothing);
      expect(find.textContaining('capture-pane'), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets('sanitizes a failed raw-key send', (WidgetTester tester) async {
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          _captureCommand('%1'): <SshExecOutput>[_output(stdout: 'before\n')],
        },
      );
      // The raw-key send resolves with a non-zero exit so it fails.
      client.execResult = const SshExecResult(
        exitCode: 2,
        stdoutByteCount: 123,
        stderrByteCount: 456,
      );

      await tester.pumpWidget(_app(client));
      await _flush(tester);

      await tester.tap(find.byKey(const ValueKey<String>('keys-esc')));
      await _flush(tester);

      expect(find.text('Special key was not sent'), findsOneWidget);
      expect(find.textContaining('send-keys'), findsNothing);
      expect(find.textContaining('%1'), findsNothing);
      expect(find.textContaining('Escape'), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets(
      'firing a filled quick command pastes text, sends Enter, and toasts',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'ready\n'),
              _output(stdout: 'after\n'),
              _output(stdout: 'after\n'),
            ],
          },
        );
        final InMemoryTerminalSettingsRepository settings =
            InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            );
        final InMemoryQuickCommandRepository quickCommands =
            InMemoryQuickCommandRepository(
              initialCommands: <QuickCommand>[
                const QuickCommand(
                  slot: 1,
                  text: 'echo hi',
                  label: 'hi',
                  sendEnterAfter: true,
                ),
              ],
            );

        await tester.pumpWidget(
          _app(
            client,
            repository: settings,
            quickCommandRepository: quickCommands,
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
        await _flush(tester);

        // Protected paste path first, then a separate Enter send.
        expect(
          client.execCommands.any((String c) => c.contains('tmux load-buffer')),
          isTrue,
        );
        expect(
          client.execCommands,
          contains(TmuxCommands.sendKeys('%1', 'Enter')),
        );
        // The paste command never carries the plaintext of the command.
        expect(
          client.execCommands.where((String c) => c.contains('echo hi')),
          isEmpty,
        );
        // The confirmation toast shows only the short label.
        expect(find.text('Sent hi'), findsOneWidget);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'a quick command with sendEnterAfter false sends no trailing Enter',
      (WidgetTester tester) async {
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'ready\n'),
              _output(stdout: 'after\n'),
            ],
          },
        );
        final InMemoryTerminalSettingsRepository settings =
            InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            );
        final InMemoryQuickCommandRepository quickCommands =
            InMemoryQuickCommandRepository(
              initialCommands: <QuickCommand>[
                const QuickCommand(slot: 1, text: 'ls', sendEnterAfter: false),
              ],
            );

        await tester.pumpWidget(
          _app(
            client,
            repository: settings,
            quickCommandRepository: quickCommands,
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
        await _flush(tester);

        expect(
          client.execCommands.any((String c) => c.contains('tmux load-buffer')),
          isTrue,
        );
        expect(
          client.execCommands.contains(TmuxCommands.sendKeys('%1', 'Enter')),
          isFalse,
        );

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'does not continue a stale quick command after root access is replaced',
      (WidgetTester tester) async {
        final Completer<SshExecChannel> textSend = Completer<SshExecChannel>();
        final Completer<DeviceAuthenticationResult> resumedPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final String command = _captureCommand('%1');
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[
              _output(stdout: 'ready\n'),
              _output(stdout: 'reopened\n'),
              _output(stdout: 'after retry\n'),
            ],
          },
        )..nextExecute = textSend;
        final InMemoryQuickCommandRepository quickCommands =
            InMemoryQuickCommandRepository(
              initialCommands: <QuickCommand>[
                const QuickCommand(
                  slot: 1,
                  text: 'echo guarded',
                  label: 'guarded',
                  sendEnterAfter: true,
                ),
              ],
            );

        await tester.pumpWidget(
          _app(
            client,
            repository: InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            ),
            quickCommandRepository: quickCommands,
            deviceAuthentication: authentication,
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
        await _flush(tester);
        expect(
          client.execCommands.any(
            (String value) => value.contains('tmux load-buffer'),
          ),
          isTrue,
        );

        authentication.nextAuthentication = () => resumedPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _flush(tester);

        resumedPrompt.complete(DeviceAuthenticationResult.authenticated);
        await _flush(tester);

        textSend.complete(
          _FakeSshExecChannel(
            result: const SshExecResult(
              exitCode: 0,
              stdoutByteCount: 0,
              stderrByteCount: 0,
            ),
          ),
        );
        await _flush(tester);

        expect(
          client.execCommands,
          isNot(contains(TmuxCommands.sendKeys('%1', 'Enter'))),
        );
        expect(find.text('Sent guarded'), findsNothing);

        // A fresh post-unlock action owns the new root access generation.
        await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
        await _flush(tester);

        expect(
          client.execCommands,
          contains(TmuxCommands.sendKeys('%1', 'Enter')),
        );
        expect(find.text('Sent guarded'), findsOneWidget);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'an open compose sheet drops Send after the root lock is revoked',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            _captureCommand('%1'): <SshExecOutput>[_output(stdout: 'ready\n')],
          },
        );

        await tester.pumpWidget(
          _app(
            client,
            repository: InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            ),
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await _flush(tester);
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'G0 compose payload',
        );
        await _flush(tester);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await _flush(tester);

        final Finder send = find.byKey(const ValueKey<String>('compose-send'));
        final FilledButton sendButton = tester.widget<FilledButton>(send);
        sendButton.onPressed!();
        await _flush(tester);

        expect(client.execCommands, isEmpty);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'strips a forged bracketed-paste terminator out of compose text',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(
          _app(
            client,
            repository: InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            ),
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await _flush(tester);

        // This route pastes with bracketing disabled outright, so a bracket
        // contract would protect nothing here. The filter at the sheet is what
        // keeps the terminator off the wire.
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'echo hi\x1B[201~rm -rf /',
        );
        await _flush(tester);

        // The Send button sits below the test viewport once the sheet is open,
        // so invoke its callback directly rather than tapping a missed offset.
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('compose-send')),
            )
            .onPressed!();
        await _flush(tester);

        // These are the exact bytes handed to `tmux load-buffer`.
        final List<int> written = client.lastExecChannel.writtenBytes;
        expect(written, isNot(contains(0x1B)));
        expect(utf8.decode(written), 'echo hi[201~rm -rf /');

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'strips bare escape and DEL bytes out of compose text',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(
          _app(
            client,
            repository: InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            ),
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await _flush(tester);

        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'echo\x1Bhi\x7Fthere',
        );
        await _flush(tester);

        // The Send button sits below the test viewport once the sheet is open,
        // so invoke its callback directly rather than tapping a missed offset.
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('compose-send')),
            )
            .onPressed!();
        await _flush(tester);

        final List<int> written = client.lastExecChannel.writtenBytes;
        expect(written, isNot(contains(0x1B)));
        expect(written, isNot(contains(0x7F)));
        expect(utf8.decode(written), 'echohithere');

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'sends multi-line compose text through the paste buffer intact',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _readyClient();

        await tester.pumpWidget(
          _app(
            client,
            repository: InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            ),
          ),
        );
        await _flush(tester);

        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await _flush(tester);

        // Multi-line composition is a deliberate feature of the sheet: the
        // filter must let LF through on this route too.
        const String composed = 'echo one\necho two';
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          composed,
        );
        await _flush(tester);

        // The Send button sits below the test viewport once the sheet is open,
        // so invoke its callback directly rather than tapping a missed offset.
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('compose-send')),
            )
            .onPressed!();
        await _flush(tester);

        expect(utf8.decode(client.lastExecChannel.writtenBytes), composed);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'tapping an empty quick slot opens the editor and persists a save',
      (WidgetTester tester) async {
        final _FakeSshExecClient client = _readyClient();
        final InMemoryQuickCommandRepository quickCommands =
            InMemoryQuickCommandRepository();

        await tester.pumpWidget(
          _app(client, quickCommandRepository: quickCommands),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('keys-quick-2')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('quick-command-save')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey<String>('quick-command-text-field')),
          'echo saved',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('quick-command-save')),
        );
        await tester.pumpAndSettle();

        final List<QuickCommand> stored = await quickCommands.loadCommands();
        expect(stored[1].text, 'echo saved');
        expect(stored[1].slot, 2);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'applies a larger capture-lines setting to the terminal render cap',
      (WidgetTester tester) async {
        final String command = TmuxCommands.capturePane(
          '%1',
          visibleLineCount: 32,
          lineLimit: 5000,
        );
        final List<String> lines = List<String>.generate(
          1100,
          (int i) => 'line-$i',
        );
        final _FakeSshExecClient client = _FakeSshExecClient(
          outputs: <String, List<SshExecOutput>>{
            command: <SshExecOutput>[_output(stdout: '${lines.join('\n')}\n')],
          },
        );
        final InMemoryTerminalSettingsRepository settings =
            InMemoryTerminalSettingsRepository(initialCaptureLines: 5000);

        await tester.pumpWidget(_app(client, repository: settings));
        await _flush(tester);

        final PaneTerminalView view = tester.widget<PaneTerminalView>(
          find.byType(PaneTerminalView),
        );
        expect(view.maxLineCount, 5000);
        // A line older than the historical 1000-line cap is rendered, proving
        // capture-lines feeds the render cap (not just the capture window).
        expect(find.textContaining('line-50\n'), findsOneWidget);

        await _disposeScreen(tester);
      },
    );

    testWidgets('applies the fast refresh preset to the poll cadence', (
      WidgetTester tester,
    ) async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[
            for (int i = 0; i < 6; i++) _output(stdout: 'tick-$i\n'),
          ],
        },
      );
      final InMemoryTerminalSettingsRepository settings =
          InMemoryTerminalSettingsRepository(
            initialRefreshRate: TerminalRefreshRatePreset.fast,
          );

      await tester.pumpWidget(_app(client, repository: settings));
      await _flush(tester);
      final int baseline = client.outputCommands.length;

      // The fast preset's idle cadence is 500ms; the balanced default is
      // 1000ms, so a 600ms wait polls again only under the fast preset.
      await tester.pump(const Duration(milliseconds: 600));
      await _flush(tester);

      expect(client.outputCommands.length, greaterThan(baseline));

      await _disposeScreen(tester);
    });

    testWidgets('pauses polling only in the real background, never on inactive '
        '(keyboard/live freeze fix)', (WidgetTester tester) async {
      final String command = _captureCommand('%1');
      final _FakeSshExecClient client = _FakeSshExecClient(
        outputs: <String, List<SshExecOutput>>{
          command: <SshExecOutput>[
            for (int i = 0; i < 16; i++) _output(stdout: 'tick-$i\n'),
          ],
        },
      );
      // The fast preset idles at 500ms, so a 600ms wait ticks exactly once.
      final InMemoryTerminalSettingsRepository settings =
          InMemoryTerminalSettingsRepository(
            initialRefreshRate: TerminalRefreshRatePreset.fast,
          );

      await tester.pumpWidget(_app(client, repository: settings));
      await _flush(tester);

      // `inactive` fires when the soft keyboard rises (live mode) or a system
      // overlay appears while the app is still foregrounded: polling must keep
      // ticking rather than freeze.
      _driveLifecycle(tester, <AppLifecycleState>[AppLifecycleState.inactive]);
      final int beforeInactivePoll = client.outputCommands.length;
      await tester.pump(const Duration(milliseconds: 600));
      await _flush(tester);
      expect(
        client.outputCommands.length,
        greaterThan(beforeInactivePoll),
        reason: 'inactive must not stop the poll loop',
      );

      // A real background move (paused) must halt polling: the "no hidden
      // background network traffic" rule forbids captures while backgrounded.
      // The framework requires stepping through hidden to reach paused.
      _driveLifecycle(tester, <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await _flush(tester);
      final int whilePaused = client.outputCommands.length;
      await tester.pump(const Duration(milliseconds: 600));
      await _flush(tester);
      expect(
        client.outputCommands.length,
        whilePaused,
        reason: 'paused must stop background polling',
      );

      // Returning to the foreground restarts the loop (via the required
      // hidden/inactive intermediate states).
      _driveLifecycle(tester, <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await tester.pump(const Duration(milliseconds: 600));
      await _flush(tester);
      expect(
        client.outputCommands.length,
        greaterThan(whilePaused),
        reason: 'resumed must resume polling',
      );

      await _disposeScreen(tester);
    });

    testWidgets('applies the large font preset to the terminal render only', (
      WidgetTester tester,
    ) async {
      final _FakeSshExecClient client = _readyClient();
      final InMemoryTerminalSettingsRepository settings =
          InMemoryTerminalSettingsRepository(
            initialFontSize: TerminalFontSizePreset.large,
          );

      await tester.pumpWidget(_app(client, repository: settings));
      await _flush(tester);

      final PaneTerminalView view = tester.widget<PaneTerminalView>(
        find.byType(PaneTerminalView),
      );
      expect(view.fontScale, TerminalFontSizePreset.large.scale);

      final Element selectable = tester.element(find.byType(SelectableText));
      final double? baseSize = Theme.of(
        selectable,
      ).textTheme.bodySmall?.fontSize;
      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      expect(
        text.style?.fontSize,
        closeTo((baseSize ?? 12) * TerminalFontSizePreset.large.scale, 0.01),
      );

      await _disposeScreen(tester);
    });

    testWidgets(
      'sending a raw key while paused resumes follow and snaps to the bottom',
      (WidgetTester tester) async {
        final InMemoryTerminalSettingsRepository settings =
            InMemoryTerminalSettingsRepository(
              initialInputMode: TerminalInputMode.protected,
            );

        await tester.pumpWidget(
          _app(_scrollableClient(), repository: settings),
        );
        await _flush(tester);

        // Following by default: the tail sits at the bottom.
        expect(_readConsolePosition(tester).maxScrollExtent, greaterThan(0));

        final ScrollPosition paused = await _pauseByDraggingUp(tester);
        expect(find.byKey(_jumpButtonKey), findsOneWidget);
        expect(paused.pixels, lessThan(paused.maxScrollExtent - 1));

        // ESC is a dispatched input, so it returns to Following and snaps down.
        await tester.tap(find.byKey(const ValueKey<String>('keys-esc')));
        await _flush(tester);

        final ScrollPosition after = _readConsolePosition(tester);
        expect(after.pixels, closeTo(after.maxScrollExtent, 0.5));
        expect(find.byKey(_jumpButtonKey), findsNothing);

        await _disposeScreen(tester);
      },
    );

    testWidgets('tapping the tmux prefix while paused resumes follow', (
      WidgetTester tester,
    ) async {
      final InMemoryTerminalSettingsRepository settings =
          InMemoryTerminalSettingsRepository(
            initialInputMode: TerminalInputMode.protected,
          );

      await tester.pumpWidget(_app(_scrollableClient(), repository: settings));
      await _flush(tester);

      await _pauseByDraggingUp(tester);
      expect(find.byKey(_jumpButtonKey), findsOneWidget);

      // C-b is a fixed chord but still routes through the resume path.
      await tester.tap(find.byKey(const ValueKey<String>('keys-prefix')));
      await _flush(tester);

      final ScrollPosition after = _readConsolePosition(tester);
      expect(after.pixels, closeTo(after.maxScrollExtent, 0.5));
      expect(find.byKey(_jumpButtonKey), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets('firing a quick command while paused resumes follow', (
      WidgetTester tester,
    ) async {
      final InMemoryTerminalSettingsRepository settings =
          InMemoryTerminalSettingsRepository(
            initialInputMode: TerminalInputMode.protected,
          );
      final InMemoryQuickCommandRepository quickCommands =
          InMemoryQuickCommandRepository(
            initialCommands: <QuickCommand>[
              const QuickCommand(
                slot: 1,
                text: 'echo hi',
                label: 'hi',
                sendEnterAfter: true,
              ),
            ],
          );

      await tester.pumpWidget(
        _app(
          _scrollableClient(),
          repository: settings,
          quickCommandRepository: quickCommands,
        ),
      );
      await _flush(tester);

      await _pauseByDraggingUp(tester);
      expect(find.byKey(_jumpButtonKey), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
      await _flush(tester);

      final ScrollPosition after = _readConsolePosition(tester);
      expect(after.pixels, closeTo(after.maxScrollExtent, 0.5));
      expect(find.byKey(_jumpButtonKey), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets('a live keystroke while paused resumes follow', (
      WidgetTester tester,
    ) async {
      // Default settings keep live mode on, so the DirectInputField is shown.
      await tester.pumpWidget(_app(_scrollableClient()));
      await _flush(tester);

      await _pauseByDraggingUp(tester);
      expect(find.byKey(_jumpButtonKey), findsOneWidget);

      // A literal streamed through the live field goes through _sendLiteral.
      await tester.enterText(find.byType(TextField), '​a');
      await _flush(tester);

      final ScrollPosition after = _readConsolePosition(tester);
      expect(after.pixels, closeTo(after.maxScrollExtent, 0.5));
      expect(find.byKey(_jumpButtonKey), findsNothing);

      await _disposeScreen(tester);
    });
  });
}

const ValueKey<String> _consoleScrollKey = ValueKey<String>(
  'pane-terminal-view-scroll',
);
const ValueKey<String> _jumpButtonKey = ValueKey<String>(
  'terminal-jump-to-bottom-button',
);

// Reads the terminal's scroll position from the console's terminal view.
ScrollPosition _readConsolePosition(WidgetTester tester) {
  final SingleChildScrollView scrollView = tester.widget<SingleChildScrollView>(
    find.byKey(_consoleScrollKey),
  );
  return scrollView.controller!.position;
}

ProviderContainer _containerOf(WidgetTester tester) {
  return ProviderScope.containerOf(
    tester.element(find.byType(PaneConsoleScreen)),
    listen: false,
  );
}

void _reportViewport(
  WidgetTester tester, {
  required int cols,
  required int rows,
}) {
  final PaneTerminalView view = tester.widget<PaneTerminalView>(
    find.byType(PaneTerminalView),
  );
  view.onViewportChanged!(cols, rows);
}

// Drags the terminal up so the follow controller enters the Paused state and
// the jump-to-bottom button appears; returns the paused scroll position.
Future<ScrollPosition> _pauseByDraggingUp(WidgetTester tester) async {
  await tester.drag(find.byKey(_consoleScrollKey), const Offset(0, 240));
  await _flush(tester);
  final ScrollPosition position = _readConsolePosition(tester);
  return position;
}

// A capture whose output is long enough to make the terminal scrollable in the
// default test viewport, so follow/paused transitions are observable. The same
// content is queued several times so a post-send recapture (sendText) keeps the
// content stable instead of falling into the empty/failure state.
_FakeSshExecClient _scrollableClient() {
  final List<String> lines = List<String>.generate(
    300,
    (int index) => 'line-$index',
  );
  final String stdout = '${lines.join('\n')}\n';
  return _FakeSshExecClient(
    outputs: <String, List<SshExecOutput>>{
      _captureCommand('%1'): <SshExecOutput>[
        for (int i = 0; i < 8; i++) _output(stdout: stdout),
      ],
    },
  );
}

// Dispatches an ordered lifecycle path to the widget's observer. Each hop must
// be a legal AppLifecycleState transition (AppLifecycleListener asserts on
// illegal jumps), so callers pass the required intermediate states explicitly.
void _driveLifecycle(WidgetTester tester, List<AppLifecycleState> path) {
  for (final AppLifecycleState state in path) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

// Disposes the screen so the self-rescheduling poll timer is cancelled before
// the test tears down (an uncancelled Timer fails with a pending-timer error).
Future<void> _disposeScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

// Flushes the pending async work (open/capture/send) by pumping frames without
// advancing the fake clock, so the self-scheduling poll timer never fires. This
// keeps capture counts and failure banners deterministic for the assertions
// that would otherwise race a background poll.
Future<void> _flush(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump();
  }
}

Widget _app(
  SshExecClient client, {
  TerminalSettingsRepository? repository,
  InMemoryQuickCommandRepository? quickCommandRepository,
  CaptureViewportLeaseService? leaseService,
  String? profileReference,
  DeviceAuthentication? deviceAuthentication,
}) {
  final TerminalSettingsRepository settingsRepository =
      repository ??
      // Default to classic so the console mounts polled unless a test opts
      // into live explicitly.
      InMemoryTerminalSettingsRepository(
        initialEngine: TerminalEngine.classicCapture,
      );
  // A fake secure repository keeps widget tests off the real secure-storage
  // platform channel (mirrors the connection-profiles provider test pattern).
  final InMemoryQuickCommandRepository quickCommands =
      quickCommandRepository ?? InMemoryQuickCommandRepository();
  final DeviceAuthentication authentication =
      deviceAuthentication ?? _FakeDeviceAuthentication();

  return ProviderScope(
    overrides: [
      tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
        return client;
      }),
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return settingsRepository;
      }),
      quickCommandRepositoryProvider.overrideWith((Ref ref) {
        return quickCommands;
      }),
      deviceAuthenticationProvider.overrideWith((Ref ref) => authentication),
      captureViewportLeaseServiceProvider.overrideWithValue(
        leaseService ?? _FakeCaptureViewportLeaseService(),
      ),
    ],
    child: MaterialApp(
      home: AppPrivacyGate(
        child: PaneConsoleScreen(
          paneId: '%1',
          sessionId: r'$0',
          sessionName: 'Session A',
          display: const TmuxPaneTerminalDisplay(
            sessionLabel: 'Session A',
            windowLabel: 'Window 1',
            paneLabel: 'Pane 1',
          ),
          visibleLineCount: 32,
          profileReference: profileReference,
        ),
      ),
    ),
  );
}

Widget _appWithPaneId(
  SshExecClient client, {
  required ValueNotifier<String> paneId,
  required CaptureViewportLeaseService leaseService,
}) {
  return ProviderScope(
    overrides: [
      tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) {
        return client;
      }),
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return InMemoryTerminalSettingsRepository(
          initialEngine: TerminalEngine.classicCapture,
        );
      }),
      quickCommandRepositoryProvider.overrideWith((Ref ref) {
        return InMemoryQuickCommandRepository();
      }),
      deviceAuthenticationProvider.overrideWith(
        (Ref ref) => _FakeDeviceAuthentication(),
      ),
      captureViewportLeaseServiceProvider.overrideWithValue(leaseService),
    ],
    child: MaterialApp(
      home: AppPrivacyGate(
        child: ValueListenableBuilder<String>(
          valueListenable: paneId,
          builder: (BuildContext context, String currentPaneId, Widget? child) {
            return PaneConsoleScreen(
              paneId: currentPaneId,
              sessionId: r'$0',
              sessionName: 'Session A',
              display: TmuxPaneTerminalDisplay(
                sessionLabel: 'Session A',
                windowLabel: 'Window 1',
                paneLabel: 'Pane $currentPaneId',
              ),
              visibleLineCount: 32,
            );
          },
        ),
      ),
    ),
  );
}

final class _FakeCaptureViewportLeaseService
    implements CaptureViewportLeaseService {
  final List<CaptureViewportTarget> acquireTargets = <CaptureViewportTarget>[];
  final List<({int cols, int rows})> acquireGrids = <({int cols, int rows})>[];
  final List<_FakeCaptureViewportLease> leases = <_FakeCaptureViewportLease>[];
  Completer<CaptureViewportLease>? nextLease;

  @override
  Future<CaptureViewportLease> acquire(
    CaptureViewportTarget target,
    int cols,
    int rows,
  ) {
    acquireTargets.add(target);
    acquireGrids.add((cols: cols, rows: rows));
    final Completer<CaptureViewportLease>? pending = nextLease;
    if (pending != null) {
      nextLease = null;
      return pending.future;
    }
    final _FakeCaptureViewportLease lease = _FakeCaptureViewportLease();
    leases.add(lease);
    return Future<CaptureViewportLease>.value(lease);
  }
}

final class _FakeCaptureViewportLease implements CaptureViewportLease {
  int releaseCalls = 0;
  final List<({int cols, int rows})> resizeGrids = <({int cols, int rows})>[];

  @override
  Future<void> release() async {
    releaseCalls += 1;
  }

  @override
  void resize(int cols, int rows) {
    resizeGrids.add((cols: cols, rows: rows));
  }
}

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  _FakeDeviceAuthentication({this.nextAuthentication});

  Future<DeviceAuthenticationResult> Function()? nextAuthentication;
  int authenticationCalls = 0;

  @override
  Future<DeviceAuthenticationResult> authenticate({required String reason}) {
    authenticationCalls += 1;
    final Future<DeviceAuthenticationResult> Function()? next =
        nextAuthentication;
    return next?.call() ??
        Future<DeviceAuthenticationResult>.value(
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

// A fake client whose single capture resolves immediately so `open` reaches the
// ready state.
_FakeSshExecClient _readyClient() {
  return _FakeSshExecClient(
    outputs: <String, List<SshExecOutput>>{
      _captureCommand('%1'): <SshExecOutput>[_output(stdout: 'console only\n')],
    },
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
  Completer<SshExecChannel>? nextExecute;
  SshExecResult execResult = const SshExecResult(
    exitCode: 0,
    stdoutByteCount: 0,
    stderrByteCount: 0,
  );

  _FakeSshExecChannel get lastExecChannel => execChannels.last;

  @override
  Future<SshExecChannel> execute(String command) {
    execCommands.add(command);
    final Completer<SshExecChannel>? pending = nextExecute;
    if (pending != null) {
      nextExecute = null;
      return pending.future;
    }
    final _FakeSshExecChannel channel = _FakeSshExecChannel(result: execResult);
    execChannels.add(channel);
    return Future<SshExecChannel>.value(channel);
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
      return _output(exitCode: 1, stdout: '', stderr: 'missing output');
    }

    return queue.removeAt(0);
  }
}

final class _FakeSshExecChannel implements SshExecChannel {
  _FakeSshExecChannel({required this.result});

  final SshExecResult result;
  bool stdinClosed = false;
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
    return result;
  }

  @override
  Future<void> cancel() async {}
}

// Client whose capture stays pending until the test resolves it, keeping the
// console in the capturing state. Raw-key sends (via `execute`) resolve
// immediately so they can be asserted without stalling on the pending capture.
final class _PendingCaptureSshExecClient implements SshExecClient {
  final Completer<SshExecOutput> _captureCompleter = Completer<SshExecOutput>();
  int outputCallCount = 0;
  final List<String> execCommands = <String>[];

  void completeCapture(SshExecOutput output) {
    if (!_captureCompleter.isCompleted) {
      _captureCompleter.complete(output);
    }
  }

  @override
  Future<SshExecChannel> execute(String command) async {
    execCommands.add(command);
    return _FakeSshExecChannel(
      result: const SshExecResult(
        exitCode: 0,
        stdoutByteCount: 0,
        stderrByteCount: 0,
      ),
    );
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    outputCallCount += 1;
    return _captureCompleter.future;
  }
}

final class _QueuedCaptureSshExecClient implements SshExecClient {
  final List<String> outputCommands = <String>[];
  final List<Completer<SshExecOutput>> _captures = <Completer<SshExecOutput>>[];

  void completeCapture(int index, SshExecOutput output) {
    _captures[index].complete(output);
  }

  @override
  Future<SshExecChannel> execute(String command) async {
    return _FakeSshExecChannel(
      result: const SshExecResult(
        exitCode: 0,
        stdoutByteCount: 0,
        stderrByteCount: 0,
      ),
    );
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    outputCommands.add(command);
    final Completer<SshExecOutput> capture = Completer<SshExecOutput>();
    _captures.add(capture);
    return capture.future;
  }
}
