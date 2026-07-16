import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/active_live_terminal_intent.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/active_terminal_supervisor_provider.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/providers/capture_viewport_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/streaming_terminal_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/platform/terminal_foreground_service.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/widgets/terminal/terminal_console_keys_bar.dart';
import 'package:telemux/widgets/terminal/streaming_terminal_view.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';
import 'package:xterm/xterm.dart' show Terminal, TerminalView;

void main() {
  group('StreamingConsoleScreen', () {
    testWidgets(
      'renders a TerminalView and streams decoded bytes into the engine',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        expect(find.byType(TerminalView), findsOneWidget);
        expect(client.openedSessions, hasLength(1));

        // Remote bytes for "hi" reach the shared xterm buffer.
        client.openedSessions.single.emit(<int>[0x68, 0x69]);
        await _settle(tester);

        final ProviderContainer container = _containerOf(tester);
        expect(
          container
              .read(streamingTerminalProvider.notifier)
              .terminal
              .buffer
              .getText(),
          contains('hi'),
        );

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'shows a not-connected message when there is no active client',
      (WidgetTester tester) async {
        await tester.pumpWidget(_app(null));
        await _settle(tester);

        expect(find.text('Not connected'), findsOneWidget);
        expect(find.byType(TerminalView), findsNothing);
        expect(tester.takeException(), isNull);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'rejects a pane Live route without a stable profile reference',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _RecoveringStreamingPort stream = _RecoveringStreamingPort();
        final PaneConsoleLaunchTarget target = PaneConsoleLaunchTarget(
          paneId: '%3',
          sessionId: r'$0',
          sessionName: 'main',
          visibleLineCount: 32,
          display: const TmuxPaneTerminalDisplay(
            sessionLabel: 'main',
            windowLabel: 'Window 1: work',
            paneLabel: 'Pane 1',
          ),
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: target,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            streamingPort: stream,
          ),
        );
        await _settle(tester);

        expect(find.text('Terminal unavailable'), findsOneWidget);
        expect(find.byType(TerminalView), findsNothing);
        expect(find.byType(TerminalConsoleKeysBar), findsNothing);
        expect(stream.opens, 0);
        expect(client.openedCommands, isEmpty);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'opens a shell when the interactive client appears after mount',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_appFromClientProvider());
        await _settle(tester);

        expect(find.text('Not connected'), findsOneWidget);
        expect(client.openedSessions, isEmpty);

        final ProviderContainer container = _containerOf(tester);
        container
            .read(_mutableInteractiveClientProvider.notifier)
            .setClient(client);
        await _settle(tester);

        expect(find.byType(TerminalView), findsOneWidget);
        expect(client.openedSessions, hasLength(1));

        await _disposeScreen(tester);
      },
    );

    testWidgets('shows a sanitized banner on failure without leaking payload', (
      WidgetTester tester,
    ) async {
      final _FakeInteractiveClient client = _FakeInteractiveClient(
        openError: const SshInteractiveException(
          SshInteractiveFailureKind.ptyOpenFailed,
        ),
      );

      await tester.pumpWidget(_app(client));
      await _settle(tester);

      expect(find.text('Terminal stream unavailable'), findsOneWidget);
      // Neither the raw exception nor the enum kind may reach the surface.
      expect(find.textContaining('ptyOpenFailed'), findsNothing);
      expect(find.textContaining('SshInteractiveException'), findsNothing);

      await _disposeScreen(tester);
    });

    testWidgets(
      'closes the session on background and re-opens a fresh one on resume',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        expect(client.openedSessions, hasLength(1));
        final _FakeShellSession first = client.openedSessions.single;
        final ProviderContainer container = _containerOf(tester);
        final Terminal firstTerminal = container
            .read(streamingTerminalProvider.notifier)
            .terminal;
        final TerminalConsoleKeysBar staleKeysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );
        final int firstWriteCount = first.writes.length;

        // Background the app through the legal lifecycle path. The streaming
        // controller tears the session down at `hidden`.
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        await _settle(tester);
        expect(first.closed, isTrue);

        // Returning to the foreground re-opens a brand new session on the same
        // client (a plain shell is fresh on reconnect).
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        expect(client.openedSessions, hasLength(2));
        expect(client.openedSessions.last, isNot(same(first)));
        final _FakeShellSession second = client.openedSessions.last;
        expect(
          container.read(streamingTerminalProvider.notifier).terminal,
          isNot(same(firstTerminal)),
        );

        // A pre-lock callback cannot regain input access after this fresh root
        // unlock, even though the terminal itself reopened successfully.
        staleKeysBar.onKeyPressed('z');
        await tester.pump();
        expect(first.writes, hasLength(firstWriteCount));
        expect(second.writes, isEmpty);
        final TerminalConsoleKeysBar currentKeysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );
        currentKeysBar.onKeyPressed('z');
        await tester.pump();
        expect(utf8.decode(_recordedBytes(second)), contains('z'));

        // Tearing the screen down must not leave a leaked controller or timer.
        await _disposeScreen(tester);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'waits for root unlock before reopening a foreground-only shell',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> resumedPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(client, deviceAuthentication: authentication),
        );
        await _settle(tester);
        expect(client.openedSessions, hasLength(1));

        authentication.nextAuthentication = () => resumedPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        expect(client.openedSessions, hasLength(1));
        expect(find.text('TeleMux is locked'), findsOneWidget);

        resumedPrompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);
        expect(client.openedSessions, hasLength(2));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'keeps a cold-start plain shell closed until the root prompt succeeds',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(client, deviceAuthentication: authentication),
        );
        await _settle(tester);

        expect(find.text('TeleMux is locked'), findsOneWidget);
        expect(client.openedSessions, isEmpty);
        expect(authentication.authenticationCalls, 1);

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);

        expect(client.openedSessions, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'releases cold-start and resume shell intents together after root unlock',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(client, deviceAuthentication: authentication),
        );
        await _settle(tester);
        expect(client.openedSessions, isEmpty);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);
        expect(client.openedSessions, isEmpty);

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);
        expect(client.openedSessions, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'keeps a plain shell closed after cancellation until a later retry unlocks',
      (WidgetTester tester) async {
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(
              authenticationResult: DeviceAuthenticationResult.cancelled,
            );
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(client, deviceAuthentication: authentication),
        );
        await _settle(tester);
        expect(find.text('Retry'), findsOneWidget);
        expect(client.openedSessions, isEmpty);

        await tester.tap(find.text('Retry'));
        await _settle(tester);
        expect(authentication.authenticationCalls, 2);
        expect(client.openedSessions, isEmpty);

        authentication.authenticationResult =
            DeviceAuthenticationResult.authenticated;
        await tester.tap(find.text('Retry'));
        await _settle(tester);

        expect(authentication.authenticationCalls, 3);
        expect(client.openedSessions, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'keys-bar Enter emits a CR (0x0D) and a literal reaches the pty verbatim',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        final _FakeShellSession session = client.openedSessions.single;

        // Tapping the keys-bar RET control encodes an Enter -> carriage return.
        await tester.tap(find.byKey(const ValueKey<String>('keys-ret')));
        await tester.pump();
        expect(_recordedBytes(session), contains(0x0D));
        expect(_recordedBytes(session), isNot(contains(0x0A)));

        // A plain literal reaches the pty as its own byte ('x' == 0x78).
        final TerminalConsoleKeysBar keysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );
        keysBar.onKeyPressed('x');
        await tester.pump();
        expect(_recordedBytes(session), contains(0x78));

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'firing a quick command sends its text bytes followed by a CR (0x0D)',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        final _FakeShellSession session = client.openedSessions.single;
        final TerminalConsoleKeysBar keysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );

        keysBar.onQuickCommandFire(
          const QuickCommand(slot: 1, text: 'ls', sendEnterAfter: true),
        );
        await tester.pump();

        // 'l', 's', then a bare carriage return — no line feed inserted.
        expect(_recordedBytes(session), <int>[0x6C, 0x73, 0x0D]);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'submitting multi-line compose text sends it with no trailing CR added',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        final _FakeShellSession session = client.openedSessions.single;

        // Open the compose sheet from the keys bar and let it slide fully in.
        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        const String composed = 'echo one\necho two';
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          composed,
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // The pasted text reaches stdin verbatim; we never append a CR (0x0D).
        expect(utf8.decode(_recordedBytes(session)), composed);
        expect(_recordedBytes(session), isNot(contains(0x0D)));

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'strips a forged bracketed-paste terminator out of compose text',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        final _FakeShellSession session = client.openedSessions.single;

        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // This route brackets the paste only if the remote enabled DECSET 2004,
        // which defaults to off and which the app never reads. A surviving
        // terminator would close the bracket early and hand `rm -rf /` to the
        // shell as keystrokes.
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'echo hi\x1B[201~rm -rf /',
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        final List<int> recorded = _recordedBytes(session);
        expect(recorded, isNot(contains(0x1B)));
        expect(utf8.decode(recorded), 'echo hi[201~rm -rf /');

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'strips a bare escape byte out of compose text before stdin',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        final _FakeShellSession session = client.openedSessions.single;

        await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'echo\x1Bhi',
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        final List<int> recorded = _recordedBytes(session);
        expect(recorded, isNot(contains(0x1B)));
        expect(utf8.decode(recorded), 'echohi');

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'rejects a compose callback captured before relock after the next unlock',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> relockPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _TestTerminalForegroundService service =
            _TestTerminalForegroundService(
              permission: TerminalForegroundServicePermissionStatus.granted,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);
        final _FakeShellSession session = client.openedSessions.single;
        final TerminalConsoleKeysBar generationZeroKeysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );

        generationZeroKeysBar.onInputTap();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'stale-compose',
        );
        await tester.pump();

        authentication.nextAuthentication = () => relockPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);
        expect(find.text('TeleMux is locked'), findsOneWidget);

        relockPrompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);

        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('compose-send')),
            )
            .onPressed!();
        await _settle(tester);
        expect(_recordedBytes(session), isEmpty);
        expect(
          find.byKey(const ValueKey<String>('compose-send')),
          findsNothing,
        );

        final TerminalConsoleKeysBar generationOneKeysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );
        generationOneKeysBar.onInputTap();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.enterText(
          find.byKey(const ValueKey<String>('compose-field')),
          'fresh-compose',
        );
        await tester.pump();
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('compose-send')),
            )
            .onPressed!();
        await _settle(tester);
        expect(utf8.decode(_recordedBytes(session)), 'fresh-compose');

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'rejects stale keys-bar quick and direct input after the next unlock',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> relockPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(client, deviceAuthentication: authentication),
        );
        await _settle(tester);
        final _FakeShellSession firstSession = client.openedSessions.single;
        final TerminalConsoleKeysBar generationZeroKeysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );

        authentication.nextAuthentication = () => relockPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);
        relockPrompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);

        generationZeroKeysBar.onKeyPressed('stale-direct');
        generationZeroKeysBar.onQuickCommandFire(
          const QuickCommand(
            slot: 1,
            text: 'stale-quick',
            sendEnterAfter: true,
          ),
        );
        await tester.pump();
        expect(_recordedBytes(firstSession), isEmpty);
        expect(_recordedBytes(client.openedSessions.last), isEmpty);

        final TerminalConsoleKeysBar generationOneKeysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );
        generationOneKeysBar.onKeyPressed('fresh-direct');
        generationOneKeysBar.onQuickCommandFire(
          const QuickCommand(
            slot: 1,
            text: 'fresh-quick',
            sendEnterAfter: true,
          ),
        );
        await tester.pump();
        expect(
          utf8.decode(_recordedBytes(client.openedSessions.last)),
          'fresh-directfresh-quick\r',
        );

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'an unknown special-key name is a no-op: no bytes and no throw',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        final _FakeShellSession session = client.openedSessions.single;
        final TerminalConsoleKeysBar keysBar = tester
            .widget<TerminalConsoleKeysBar>(
              find.byType(TerminalConsoleKeysBar),
            );

        keysBar.onSpecialKeyPressed('Nonsense');
        await tester.pump();

        expect(_recordedBytes(session), isEmpty);
        expect(tester.takeException(), isNull);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'fit-enabled tmuxAttach opens with measured viewport geometry',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final PaneConsoleLaunchTarget target = PaneConsoleLaunchTarget(
          paneId: '%3',
          sessionId: r'$0',
          sessionName: 'main',
          visibleLineCount: 32,
          display: const TmuxPaneTerminalDisplay(
            sessionLabel: 'main',
            windowLabel: 'Window 1: work',
            paneLabel: 'Pane 1',
          ),
          profileReference: 'connection-test',
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: target,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        // The stream attaches to the pane's session instead of opening a shell.
        expect(client.shellOpens, 0);
        expect(client.openedCommands, hasLength(1));
        expect(client.openedCommandPtys, hasLength(1));
        final Size viewport = tester.getSize(find.byType(TerminalView));
        final int expectedCols =
            (viewport.width / (StreamingTerminalView.baseFontSize * 0.6))
                .floor();
        final int expectedRows =
            (viewport.height /
                    (StreamingTerminalView.baseFontSize *
                        StreamingTerminalView.lineHeightFactor))
                .floor();
        expect(
          client.openedCommands.single,
          allOf(
            contains("expected_session_id='\$0'"),
            isNot(contains('tmux attach-session -f ignore-size')),
            contains("pane_id='%3'"),
          ),
        );
        expect(client.openedCommandPtys.single.cols, expectedCols);
        expect(client.openedCommandPtys.single.rows, expectedRows);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'fit-disabled focused tmux attach uses the default PTY geometry',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialLivePaneFocus: true,
              initialLivePaneFit: false,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            repository: repository,
          ),
        );
        await _settle(tester);

        expect(
          _containerOf(tester).read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.activeForeground,
        );
        expect(client.openedCommands, hasLength(1));
        expect(client.openedCommands.single, contains('@telemux_focus_owner'));
        expect(client.openedCommands.single, contains('resize-pane -Z'));
        expect(client.openedCommands.single, contains('-f ignore-size'));
        expect(client.openedCommandPtys.single.cols, 80);
        expect(client.openedCommandPtys.single.rows, 24);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'fit-disabled full-layout tmux attach uses the default PTY geometry',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialLivePaneFocus: false,
              initialLivePaneFit: false,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            repository: repository,
          ),
        );
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(client.openedCommands.single, isNot(contains('resize-pane -Z')));
        expect(client.openedCommands.single, contains('-f ignore-size'));
        expect(client.openedCommandPtys.single.cols, 80);
        expect(client.openedCommandPtys.single.rows, 24);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'an alternate-buffer Live drag queries and scrolls tmux history',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _FakeSshExecClient execClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
          ],
          outputs: <SshExecOutput>[
            _successfulExecOutput(r'$0|%3|0'),
            _successfulExecOutput(),
          ],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            execClient: execClient,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        _containerOf(tester)
            .read(streamingTerminalProvider.notifier)
            .terminal
            .write('\x1B[?1049h');
        await tester.pump();

        final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
          find.byType(StreamingTerminalView),
        );
        view.onAlternateBufferScroll!(20);
        await _settle(tester);

        expect(execClient.commands, hasLength(2));
        expect(execClient.remainingExpectedCommands, isZero);
        expect(find.text('Terminal history is unavailable'), findsNothing);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'a Live upward gesture returns owned history to tail and hides its button',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _FakeSshExecClient execClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
            _scrollDownCommand(1),
            _cancelHistoryCommand(),
          ],
          outputs: <FutureOr<SshExecOutput>>[
            _successfulExecOutput(r'$0|%3|0'),
            _successfulExecOutput(),
            _successfulExecOutput(),
            _successfulExecOutput(),
          ],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            execClient: execClient,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        _containerOf(tester)
            .read(streamingTerminalProvider.notifier)
            .terminal
            .write('\x1B[?1049h');
        await tester.pump();
        final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
          find.byType(StreamingTerminalView),
        );
        final void Function(double)? historyScroll =
            view.onAlternateBufferScroll;
        expect(historyScroll, isNotNull);

        historyScroll!(20);
        await _settle(tester);
        final Finder jumpButton = find.byKey(
          const ValueKey<String>('terminal-jump-to-bottom-button'),
        );
        expect(jumpButton, findsOneWidget);
        expect(execClient.commands, hasLength(2));
        expect(execClient.commands[1], contains('scroll-up'));

        historyScroll(-20);
        await _settle(tester);

        expect(execClient.commands, hasLength(4));
        expect(execClient.remainingExpectedCommands, isZero);
        expect(jumpButton, findsNothing);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'a same-client supervisor generation keeps owned history and its button',
      (WidgetTester tester) async {
        final _AlwaysOpenStreamingPort stream = _AlwaysOpenStreamingPort();
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _FakeSshExecClient execClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
            _scrollDownCommand(1),
            _cancelHistoryCommand(),
          ],
          outputs: <FutureOr<SshExecOutput>>[
            _successfulExecOutput(r'$0|%3|0'),
            _successfulExecOutput(),
            _successfulExecOutput(),
            _successfulExecOutput(),
          ],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            execClient: execClient,
            streamingPort: stream,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        final ProviderContainer container = _containerOf(tester);
        container
            .read(streamingTerminalProvider.notifier)
            .terminal
            .write('\x1B[?1049h');
        await tester.pump();
        final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
          find.byType(StreamingTerminalView),
        );
        view.onAlternateBufferScroll!(20);
        await _settle(tester);

        final Finder jumpButton = find.byKey(
          const ValueKey<String>('terminal-jump-to-bottom-button'),
        );
        expect(jumpButton, findsOneWidget);
        expect(execClient.commands, hasLength(2));

        await container.read(activeTerminalSupervisorProvider.notifier).retry();
        await _settle(tester);

        expect(stream.opens, 2);
        expect(execClient.commands, hasLength(2));
        expect(jumpButton, findsOneWidget);

        view.onAlternateBufferScroll!(-20);
        await _settle(tester);

        expect(execClient.remainingExpectedCommands, isZero);
        expect(jumpButton, findsNothing);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'a same-client generation keeps a delayed owned history enter singular',
      (WidgetTester tester) async {
        final Completer<SshExecOutput> enter = Completer<SshExecOutput>();
        final _AlwaysOpenStreamingPort stream = _AlwaysOpenStreamingPort();
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _FakeSshExecClient execClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
          ],
          outputs: <FutureOr<SshExecOutput>>[
            _successfulExecOutput(r'$0|%3|0'),
            enter.future,
          ],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            execClient: execClient,
            streamingPort: stream,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        final ProviderContainer container = _containerOf(tester);
        container
            .read(streamingTerminalProvider.notifier)
            .terminal
            .write('\x1B[?1049h');
        await tester.pump();
        final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
          find.byType(StreamingTerminalView),
        );
        view.onAlternateBufferScroll!(20);
        await tester.pump();
        expect(execClient.commands, hasLength(2));

        await container.read(activeTerminalSupervisorProvider.notifier).retry();
        await _settle(tester);
        expect(execClient.commands, hasLength(2));

        enter.complete(_successfulExecOutput());
        await _settle(tester);
        expect(execClient.commands, hasLength(2));
        expect(
          find.byKey(const ValueKey<String>('terminal-jump-to-bottom-button')),
          findsOneWidget,
        );

        await _disposeScreen(tester);
        expect(execClient.remainingExpectedCommands, isZero);
      },
    );

    testWidgets('a Live button never appears for user-owned copy mode', (
      WidgetTester tester,
    ) async {
      final _FakeInteractiveClient client = _FakeInteractiveClient();
      final _FakeSshExecClient execClient = _FakeSshExecClient(
        expectedCommands: <String>[_historyQueryCommand(), _scrollUpCommand(1)],
        outputs: <FutureOr<SshExecOutput>>[
          _successfulExecOutput(r'$0|%3|1'),
          _successfulExecOutput(),
        ],
      );

      await tester.pumpWidget(
        _app(
          client,
          paneTarget: _paneTarget('%3'),
          execClient: execClient,
          openMode: StreamingConsoleOpenMode.tmuxAttach,
        ),
      );
      await _settle(tester);

      _containerOf(
        tester,
      ).read(streamingTerminalProvider.notifier).terminal.write('\x1B[?1049h');
      await tester.pump();
      final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
        find.byType(StreamingTerminalView),
      );
      view.onAlternateBufferScroll!(20);
      await _settle(tester);

      expect(
        find.byKey(const ValueKey<String>('terminal-jump-to-bottom-button')),
        findsNothing,
      );
      expect(execClient.commands, hasLength(2));
      expect(execClient.remainingExpectedCommands, isZero);
      expect(execClient.commands.join('\n'), isNot(contains('-X cancel')));
      await _disposeScreen(tester);
    });

    testWidgets(
      'a failed Live button action stays visible and shows one toast',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _FakeSshExecClient execClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _enterHistoryCommand(1),
            _cancelHistoryCommand(),
          ],
          outputs: <FutureOr<SshExecOutput>>[
            _successfulExecOutput(r'$0|%3|0'),
            _successfulExecOutput(),
          ],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            execClient: execClient,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        _containerOf(tester)
            .read(streamingTerminalProvider.notifier)
            .terminal
            .write('\x1B[?1049h');
        await tester.pump();
        final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
          find.byType(StreamingTerminalView),
        );
        view.onAlternateBufferScroll!(20);
        await _settle(tester);

        final Finder jumpButton = find.byKey(
          const ValueKey<String>('terminal-jump-to-bottom-button'),
        );
        execClient.enqueue(_failedExecOutput());
        await tester.tap(jumpButton);
        await _settle(tester);

        expect(execClient.commands, hasLength(3));
        expect(execClient.remainingExpectedCommands, isZero);
        expect(jumpButton, findsOneWidget);
        expect(find.text('Terminal history is unavailable'), findsOneWidget);
        await _disposeScreen(tester);
      },
    );

    testWidgets('retiring Live history clears its button despite late work', (
      WidgetTester tester,
    ) async {
      final Completer<SshExecOutput> lateScroll = Completer<SshExecOutput>();
      final _FakeInteractiveClient client = _FakeInteractiveClient();
      final _FakeSshExecClient execClient = _FakeSshExecClient(
        expectedCommands: <String>[
          _historyQueryCommand(),
          _enterHistoryCommand(1),
          _scrollUpCommand(1),
        ],
        outputs: <FutureOr<SshExecOutput>>[
          _successfulExecOutput(r'$0|%3|0'),
          _successfulExecOutput(),
          lateScroll.future,
        ],
      );
      late ActiveConnectionController connectionController;

      await tester.pumpWidget(
        _app(
          client,
          paneTarget: _paneTarget('%3'),
          execClient: execClient,
          onActiveConnectionController:
              (ActiveConnectionController controller) {
                connectionController = controller;
              },
          openMode: StreamingConsoleOpenMode.tmuxAttach,
        ),
      );
      await _settle(tester);

      _containerOf(
        tester,
      ).read(streamingTerminalProvider.notifier).terminal.write('\x1B[?1049h');
      await tester.pump();
      final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
        find.byType(StreamingTerminalView),
      );
      view.onAlternateBufferScroll!(20);
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('terminal-jump-to-bottom-button')),
        findsOneWidget,
      );

      view.onAlternateBufferScroll!(20);
      await tester.pump();
      expect(execClient.commands, hasLength(3));
      expect(execClient.remainingExpectedCommands, isZero);
      await connectionController.disconnect();
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('terminal-jump-to-bottom-button')),
        findsNothing,
      );

      lateScroll.complete(_successfulExecOutput());
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('terminal-jump-to-bottom-button')),
        findsNothing,
      );
      expect(execClient.commands, hasLength(3));
      await _disposeScreen(tester);
    });

    testWidgets(
      'a failed Live history request shows one sanitized message per controller',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _FakeSshExecClient execClient = _FakeSshExecClient(
          expectedCommands: <String>[
            _historyQueryCommand(),
            _historyQueryCommand(),
          ],
          outputs: <SshExecOutput>[_failedExecOutput(), _failedExecOutput()],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            execClient: execClient,
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        _containerOf(tester)
            .read(streamingTerminalProvider.notifier)
            .terminal
            .write('\x1B[?1049h');
        await tester.pump();
        final StreamingTerminalView view = tester.widget<StreamingTerminalView>(
          find.byType(StreamingTerminalView),
        );
        view.onAlternateBufferScroll!(20);
        await _settle(tester);
        view.onAlternateBufferScroll!(20);
        await _settle(tester);

        expect(execClient.commands, hasLength(2));
        expect(execClient.remainingExpectedCommands, isZero);
        expect(find.text('Terminal history is unavailable'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Terminal history is unavailable'), findsNothing);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'granted background continuity keeps the same pane Live terminal',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _TestTerminalForegroundService service =
            _TestTerminalForegroundService(
              permission: TerminalForegroundServicePermissionStatus.granted,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
          ),
        );
        await _settle(tester);

        final ProviderContainer container = _containerOf(tester);
        final Terminal firstTerminal = container
            .read(streamingTerminalProvider.notifier)
            .terminal;
        final _FakeShellSession firstSession = client.openedSessions.single;
        expect(service.starts, 1);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(firstSession.closed, isFalse);
        expect(
          container.read(streamingTerminalProvider.notifier).terminal,
          same(firstTerminal),
        );
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'notification denial offers foreground-only pane Live before opening',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _TestTerminalForegroundService service =
            _TestTerminalForegroundService(
              permission: TerminalForegroundServicePermissionStatus.denied,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
          ),
        );
        await _settle(tester);

        expect(
          find.byKey(const ValueKey<String>('background-continuity-prompt')),
          findsOneWidget,
        );
        expect(client.openedCommands, isEmpty);
        expect(service.permissionRequests, 0);

        await tester.tap(
          find.byKey(
            const ValueKey<String>('background-continuity-foreground-only'),
          ),
        );
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(service.permissionRequests, 0);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'waits for root unlock before reopening foreground-only pane Live',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> resumedPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _TestTerminalForegroundService service =
            _TestTerminalForegroundService(
              permission: TerminalForegroundServicePermissionStatus.denied,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);
        await tester.tap(
          find.byKey(
            const ValueKey<String>('background-continuity-foreground-only'),
          ),
        );
        await _settle(tester);
        expect(client.openedCommands, hasLength(1));

        authentication.nextAuthentication = () => resumedPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(find.text('TeleMux is locked'), findsOneWidget);

        resumedPrompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);
        expect(client.openedCommands, hasLength(2));

        _driveLifecycle(tester, <AppLifecycleState>[AppLifecycleState.resumed]);
        await _settle(tester);
        expect(client.openedCommands, hasLength(2));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'keeps a cold-start foreground-only pane Live closed until root unlock',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _TestTerminalForegroundService service =
            _TestTerminalForegroundService(
              permission: TerminalForegroundServicePermissionStatus.denied,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);

        expect(find.text('TeleMux is locked'), findsOneWidget);
        expect(client.openedCommands, isEmpty);
        expect(service.permissionRequests, 0);

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('background-continuity-prompt')),
          findsOneWidget,
        );
        expect(client.openedCommands, isEmpty);

        await tester.tap(
          find.byKey(
            const ValueKey<String>('background-continuity-foreground-only'),
          ),
        );
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'releases cold-start and resume pane Live intents once after root unlock',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);
        expect(client.openedCommands, isEmpty);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);
        expect(client.openedCommands, isEmpty);

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);
        expect(client.openedCommands, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'gates engine auto-resize by root unlock and cancels a queued relock resize',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final Completer<DeviceAuthenticationResult> relockPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _TestTerminalForegroundService service =
            _TestTerminalForegroundService(
              permission: TerminalForegroundServicePermissionStatus.granted,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);
        final _FakeShellSession session = client.openedSessions.single;
        final int resizeCountBeforeLock = session.resizes.length;
        final StreamingTerminalController controller = _containerOf(
          tester,
        ).read(streamingTerminalProvider.notifier);

        authentication.nextAuthentication = () => prompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        // TerminalView's autoResize reaches the controller through Terminal.onResize.
        controller.terminal.resize(61, 22);
        controller.terminal.resize(63, 24);
        await _settle(tester);
        expect(session.resizes, hasLength(resizeCountBeforeLock));

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await _settle(tester);
        expect(session.resizes, hasLength(resizeCountBeforeLock + 1));
        expect(session.resizes.last, (63, 24));

        final int resizeCountBeforeRelock = session.resizes.length;
        controller.terminal.resize(71, 25);
        await tester.pump(const Duration(milliseconds: 50));
        authentication.nextAuthentication = () => relockPrompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
        ]);
        await tester.pump(const Duration(milliseconds: 200));
        expect(session.resizes, hasLength(resizeCountBeforeRelock));

        relockPrompt.complete(DeviceAuthenticationResult.cancelled);
        await _settle(tester);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'cancels a foreground Live open after the screen handles background first',
      (WidgetTester tester) async {
        final Completer<TerminalForegroundServicePermissionStatus>
        supervisorPermission =
            Completer<TerminalForegroundServicePermissionStatus>();
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _GatedTerminalForegroundService service =
            _GatedTerminalForegroundService(
              permissionResults:
                  <FutureOr<TerminalForegroundServicePermissionStatus>>[
                    TerminalForegroundServicePermissionStatus.denied,
                    TerminalForegroundServicePermissionStatus.denied,
                    supervisorPermission.future,
                    TerminalForegroundServicePermissionStatus.denied,
                  ],
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            foregroundService: service,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);
        final ProviderContainer container = _containerOf(tester);
        final AppLockController lock = container.read(appLockProvider.notifier);
        await tester.tap(
          find.byKey(
            const ValueKey<String>('background-continuity-foreground-only'),
          ),
        );
        await tester.pump();

        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.opening,
        );
        expect(client.openedCommands, isEmpty);

        authentication.nextAuthentication = () => prompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
        ]);
        await tester.pump();
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.idle,
        );

        // The console observer has made the foreground Live idle while its
        // intent still exists; root locking must still cancel that pending work.
        lock.handleLifecycle(AppLifecycleState.hidden);
        lock.handleLifecycle(AppLifecycleState.paused);
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        lock.handleLifecycle(AppLifecycleState.resumed);
        await _settle(tester);

        supervisorPermission.complete(
          TerminalForegroundServicePermissionStatus.denied,
        );
        await _settle(tester);
        expect(client.openedCommands, isEmpty);

        prompt.complete(DeviceAuthenticationResult.cancelled);
        await _settle(tester);
        expect(client.openedCommands, isEmpty);

        authentication.nextAuthentication = null;
        authentication.authenticationResult =
            DeviceAuthenticationResult.temporaryLockout;
        await lock.retry();
        await _settle(tester);
        expect(client.openedCommands, isEmpty);

        authentication.authenticationResult =
            DeviceAuthenticationResult.authenticated;
        await lock.retry();
        await _settle(tester);
        expect(client.openedCommands, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets('reconnect retries once through the pane Live supervisor', (
      WidgetTester tester,
    ) async {
      final _RecoveringStreamingPort stream = _RecoveringStreamingPort();

      await tester.pumpWidget(
        _app(
          null,
          paneTarget: _paneTarget('%3'),
          openMode: StreamingConsoleOpenMode.tmuxAttach,
          streamingPort: stream,
          connectionPort: const _FailingConnectionPort(),
        ),
      );
      await _settle(tester);

      expect(
        find.byKey(const ValueKey<String>('live-reconnect-button')),
        findsOneWidget,
      );
      expect(find.textContaining('connection-test'), findsNothing);
      expect(find.textContaining(r'$0'), findsNothing);
      expect(find.textContaining('%3'), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey<String>('live-reconnect-button')),
      );
      await _settle(tester);

      expect(stream.opens, 2);
      expect(
        find.byKey(const ValueKey<String>('live-reconnect-button')),
        findsNothing,
      );
      await _disposeScreen(tester);
    });

    testWidgets(
      'cancels an in-flight Live recovery while root authentication is locked',
      (WidgetTester tester) async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final _GatedRecoveryStreamingPort stream =
            _GatedRecoveryStreamingPort();
        final _GatedRecoveryConnectionPort connection =
            _GatedRecoveryConnectionPort();

        await tester.pumpWidget(
          _app(
            null,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            streamingPort: stream,
            connectionPort: connection,
            deviceAuthentication: authentication,
          ),
        );
        await _settle(tester);
        expect(stream.opens, 1);

        await tester.tap(
          find.byKey(const ValueKey<String>('live-reconnect-button')),
        );
        await _settle(tester);
        expect(stream.opens, 2);
        expect(connection.recoveryCalls, 2);

        authentication.nextAuthentication = () => prompt.future;
        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        connection.completeRecovery();
        await _settle(tester);
        expect(stream.opens, 2);

        prompt.complete(DeviceAuthenticationResult.cancelled);
        await _settle(tester);
        expect(stream.opens, 2);

        authentication.nextAuthentication = null;
        authentication.authenticationResult =
            DeviceAuthenticationResult.authenticated;
        await tester.tap(find.text('Retry'));
        await _settle(tester);
        expect(stream.opens, 3);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'waits for the Live focus setting before starting a tmux attach',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final _GatedTerminalSettingsLoadRepository repository =
            _GatedTerminalSettingsLoadRepository(
              initialLivePaneFocus: false,
              initialLivePaneFit: false,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            repository: repository,
          ),
        );
        await _settle(tester);

        expect(client.openedCommands, isEmpty);

        repository.completeLoad();
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(client.openedCommands.single, isNot(contains('resize-pane -Z')));

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'stale viewport callbacks cannot reopen or resize a replacement Live PTY',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        final StreamingTerminalView firstView = tester
            .widget<StreamingTerminalView>(find.byType(StreamingTerminalView));
        final void Function(int cols, int rows)? staleCallback =
            firstView.onInitialViewportResize;
        expect(staleCallback, isNotNull);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        expect(client.openedCommands, hasLength(2));
        final _FakeShellSession replacement = client.openedSessions.last;

        staleCallback!(7, 8);
        await _settle(tester);

        expect(client.openedCommands, hasLength(2));
        expect(replacement.resizes, isNot(contains((7, 8))));

        replacement.completeWrapper();
        await _settle(tester);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'zero-dimensional viewport callbacks do not open or resize Live PTYs',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        final StreamingTerminalView terminalView = tester
            .widget<StreamingTerminalView>(find.byType(StreamingTerminalView));
        final void Function(int cols, int rows)? callback =
            terminalView.onInitialViewportResize;
        expect(callback, isNotNull);
        final _FakeShellSession session = client.openedSessions.single;

        callback!(0, 24);
        callback(80, 0);
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(session.resizes, isNot(contains((0, 24))));
        expect(session.resizes, isNot(contains((80, 0))));

        session.completeWrapper();
        await _settle(tester);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'a covered healthy Live route ignores late viewport callbacks',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        final StreamingTerminalView terminalView = tester
            .widget<StreamingTerminalView>(find.byType(StreamingTerminalView));
        final void Function(int cols, int rows)? lateCallback =
            terminalView.onInitialViewportResize;
        expect(lateCallback, isNotNull);

        final BuildContext consoleContext = tester.element(
          find.byType(StreamingConsoleScreen),
        );
        unawaited(
          Navigator.of(consoleContext).push<void>(
            MaterialPageRoute<void>(
              builder: (BuildContext context) =>
                  const Scaffold(body: Center(child: Text('Overlay'))),
            ),
          ),
        );
        await _settleRouteTransition(tester);

        lateCallback!(91, 27);
        await _settle(tester);

        expect(find.text('Overlay'), findsOneWidget);
        expect(client.openedCommands, hasLength(1));

        Navigator.of(tester.element(find.text('Overlay'))).pop();
        await _settleRouteTransition(tester);
        expect(client.openedCommands, hasLength(1));
        await _disposeScreen(tester);
      },
    );

    testWidgets('Back waits for the tmux wrapper cleanup before leaving Live', (
      WidgetTester tester,
    ) async {
      final _FakeShellSession first = _FakeShellSession(
        completeDoneOnClose: false,
      );
      final _FakeInteractiveClient client = _FakeInteractiveClient(
        sessions: <_FakeShellSession>[first],
      );

      await tester.pumpWidget(
        _app(
          client,
          paneTarget: _paneTarget('%3'),
          openMode: StreamingConsoleOpenMode.tmuxAttach,
          pushFromWorkspace: true,
        ),
      );
      await _settle(tester);

      final PopScope<Object?> popScope = tester.widget<PopScope<Object?>>(
        find.byWidgetPredicate((Widget widget) => widget is PopScope<Object?>),
      );
      popScope.onPopInvokedWithResult!(false, null);
      await tester.pump();

      expect(first.closed, isTrue);
      expect(find.byType(StreamingConsoleScreen), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey<String>('console-settings-button')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TerminalConsoleKeysBar>(find.byType(TerminalConsoleKeysBar))
            .enabled,
        isFalse,
      );

      first.completeWrapper();
      await _settleRouteTransition(tester);
      expect(find.byType(StreamingConsoleScreen), findsNothing);
      expect(find.text('Workspace'), findsOneWidget);
    });

    testWidgets(
      'Settings does not replace a foreground-only Live intent during reopen',
      (WidgetTester tester) async {
        final _FakeShellSession first = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final _FakeInteractiveClient client = _FakeInteractiveClient(
          sessions: <_FakeShellSession>[first],
        );
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialEngine: TerminalEngine.liveStream,
              initialLivePaneFocus: true,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            repository: repository,
          ),
        );
        await _settle(tester);

        expect(client.openedCommands.single, contains('@telemux_focus_owner'));

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await _settle(tester);

        _driveLifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        await _settle(tester);

        expect(first.closed, isTrue);
        expect(client.openedCommands, hasLength(1));

        await tester.tap(find.text('Focus live pane'));
        await _settle(tester);
        await tester.pageBack();
        await tester.pump();

        expect(client.openedCommands, hasLength(1));

        first.completeWrapper();
        await _settle(tester);

        expect(client.openedCommands, hasLength(2));
        expect(client.openedCommands.last, contains('resize-pane -Z'));

        client.openedSessions.last.completeWrapper();
        await _settle(tester);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'focus-only Settings change leaves Settings available after it closes',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialEngine: TerminalEngine.liveStream,
              initialLivePaneFocus: true,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            repository: repository,
          ),
        );
        await _settle(tester);

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await _settle(tester);
        await tester.tap(find.text('Focus live pane'));
        await _settle(tester);

        await tester.pageBack();
        await _settleRouteTransition(tester);

        expect(find.byType(TerminalSettingsScreen), findsNothing);
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey<String>('console-settings-button')),
              )
              .onPressed,
          isNotNull,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await _settle(tester);

        expect(find.byType(TerminalSettingsScreen), findsOneWidget);

        client.openedSessions.single.completeWrapper();
        await _settle(tester);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'Live settings changes do not reconnect the active pane session',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialLivePaneFocus: true,
              initialLivePaneFit: true,
            );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            repository: repository,
          ),
        );
        await _settle(tester);

        final String command = client.openedCommands.single;
        final SshPtyConfig pty = client.openedCommandPtys.single;

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await _settle(tester);
        // The added Theme section pushes the Live switches below an 800x600
        // test fold, so scroll each into view before tapping it.
        await tester.ensureVisible(find.text('Focus live pane'));
        await tester.tap(find.text('Focus live pane'));
        await _settle(tester);
        await tester.ensureVisible(find.text('Fit Live window to screen'));
        await tester.tap(find.text('Fit Live window to screen'));
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        expect(client.openedCommands.single, command);
        expect(client.openedCommandPtys.single, same(pty));

        await tester.pageBack();
        await _settle(tester);

        expect(client.openedCommands, hasLength(1));
        client.openedSessions.single.completeWrapper();
        await _settle(tester);
        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'switching back to classic with a pane target reopens the pane console',
      (WidgetTester tester) async {
        // A stream is only reachable when the engine was live, so seed it live.
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialEngine: TerminalEngine.liveStream,
            );
        final PaneConsoleLaunchTarget target = PaneConsoleLaunchTarget(
          paneId: '%1',
          sessionId: r'$0',
          sessionName: 'main',
          visibleLineCount: 32,
          display: const TmuxPaneTerminalDisplay(
            sessionLabel: 'main',
            windowLabel: 'Window 1: work',
            paneLabel: 'Pane 1',
          ),
          profileReference: 'connection-test',
        );

        await tester.pumpWidget(
          _app(null, paneTarget: target, repository: repository),
        );
        await _settle(tester);

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await _settle(tester);

        await tester.tap(find.text('Capture (adaptive)'));
        await _settle(tester);

        await tester.pageBack();
        // The `await push` in the console resumes only once the settings pop
        // animation fully completes, so pump generously (the reopened classic
        // console keeps a repeating poll timer, so pumpAndSettle can't be used).
        for (int i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }

        expect(find.byType(PaneConsoleScreen), findsOneWidget);
        expect(find.byType(StreamingConsoleScreen), findsNothing);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'switching back to classic with no pane target stays on the stream',
      (WidgetTester tester) async {
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
              initialEngine: TerminalEngine.liveStream,
            );

        // No paneTarget: the stream has no originating pane to reopen.
        await tester.pumpWidget(_app(null, repository: repository));
        await _settle(tester);

        await tester.tap(
          find.byKey(const ValueKey<String>('console-settings-button')),
        );
        await _settle(tester);

        await tester.tap(find.text('Capture (adaptive)'));
        await _settle(tester);

        await tester.pageBack();
        await _settle(tester);

        expect(find.byType(PaneConsoleScreen), findsNothing);
        expect(find.byType(StreamingConsoleScreen), findsOneWidget);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'pane-targeted Live has only Terminal Settings for engine changes',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%7'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
          ),
        );
        await _settle(tester);

        expect(
          find.byKey(const ValueKey<String>('streaming-console-mode-toggle')),
          findsNothing,
        );
        expect(find.byTooltip('Switch to capture'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('console-settings-button')),
          findsOneWidget,
        );
        expect(find.byTooltip('Terminal settings'), findsOneWidget);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'standalone shell has only Terminal Settings for engine changes',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        expect(
          find.byKey(const ValueKey<String>('streaming-console-mode-toggle')),
          findsNothing,
        );
        expect(find.byTooltip('Switch to capture'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('console-settings-button')),
          findsOneWidget,
        );
        expect(find.byTooltip('Terminal settings'), findsOneWidget);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'floats controls over the terminal with no Material AppBar',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_app(client));
        await _settle(tester);

        // The solid top bar is gone; back + settings float as discs instead.
        expect(find.byType(AppBar), findsNothing);
        expect(find.byTooltip('Back'), findsOneWidget);

        final IconButton back = tester.widget<IconButton>(
          find.byKey(const ValueKey<String>('console-back-button')),
        );
        expect(back.tooltip, 'Back');
        // Enabled while not closing so the affordance the AppBar used to provide
        // is preserved.
        expect(back.onPressed, isNotNull);

        await _disposeScreen(tester);
      },
    );

    testWidgets(
      'floating Back tears down the Live session through PopScope',
      (WidgetTester tester) async {
        final _FakeShellSession first = _FakeShellSession(
          completeDoneOnClose: false,
        );
        final _FakeInteractiveClient client = _FakeInteractiveClient(
          sessions: <_FakeShellSession>[first],
        );

        await tester.pumpWidget(
          _app(
            client,
            paneTarget: _paneTarget('%3'),
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            pushFromWorkspace: true,
          ),
        );
        await _settle(tester);

        // Tapping the floating Back must route through maybePop -> PopScope ->
        // _closeThenPop, which closes the Live session before the route pops
        // (must-fix F15); a bare Navigator.pop would skip that teardown.
        await tester.tap(
          find.byKey(const ValueKey<String>('console-back-button')),
        );
        await tester.pump();

        expect(first.closed, isTrue);
        expect(find.byType(StreamingConsoleScreen), findsOneWidget);

        first.completeWrapper();
        await _settleRouteTransition(tester);

        expect(find.byType(StreamingConsoleScreen), findsNothing);
        expect(find.text('Workspace'), findsOneWidget);
      },
    );
  });
}

// Flattens every stdin chunk the fake session recorded into a single byte list
// so byte-level assertions (CR vs LF, literal codepoints) can be made directly.
List<int> _recordedBytes(_FakeShellSession session) {
  return session.writes.expand((Uint8List chunk) => chunk).toList();
}

// Pumps a fixed number of frames advancing the fake clock so post-frame opens,
// the open future, and the resize debounce timer all resolve, without relying on
// pumpAndSettle (which would stall on any repeating animation).
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _settleRouteTransition(WidgetTester tester) async {
  for (int i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

// Dispatches an ordered lifecycle path to the widget's observer. Each hop must
// be a legal AppLifecycleState transition, so callers pass the required
// intermediate states explicitly.
void _driveLifecycle(WidgetTester tester, List<AppLifecycleState> path) {
  for (final AppLifecycleState state in path) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

// Replaces the tree so the screen disposes (cancelling the live session and
// controllers) before the test framework checks for leaks.
Future<void> _disposeScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _settle(tester);
}

ProviderContainer _containerOf(WidgetTester tester) {
  return ProviderScope.containerOf(
    tester.element(find.byType(StreamingConsoleScreen)),
    listen: false,
  );
}

Widget _app(
  SshInteractiveClient? client, {
  PaneConsoleLaunchTarget? paneTarget,
  SshExecClient? execClient,
  TerminalSettingsRepository? repository,
  TerminalForegroundService? foregroundService,
  ActiveLiveTerminalStreamingPort? streamingPort,
  ActiveLiveTerminalConnectionPort? connectionPort,
  void Function(ActiveConnectionController controller)?
  onActiveConnectionController,
  StreamingConsoleOpenMode openMode = StreamingConsoleOpenMode.plainShell,
  bool pushFromWorkspace = false,
  DeviceAuthentication? deviceAuthentication,
}) {
  final TerminalSettingsRepository settingsRepository =
      repository ?? InMemoryTerminalSettingsRepository();
  final DeviceAuthentication authentication =
      deviceAuthentication ?? _FakeDeviceAuthentication();

  return ProviderScope(
    overrides: [
      activeInteractiveClientProvider.overrideWith((Ref ref) => client),
      deviceAuthenticationProvider.overrideWith((Ref ref) => authentication),
      if (client != null && execClient != null)
        activeConnectionProvider.overrideWithBuild((
          Ref ref,
          ActiveConnectionController controller,
        ) {
          onActiveConnectionController?.call(controller);
          return ActiveConnectionState.connected(
            profileId: 'connection-test',
            profileLabel: 'Test connection',
            execClient: execClient,
            interactiveClient: client,
          );
        }),
      // Keep the settings AsyncNotifier off the real SharedPreferences channel.
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return settingsRepository;
      }),
      // Keep the quick-commands AsyncNotifier off the real secure-storage
      // channel so the keys bar renders four empty slots without a platform hit.
      quickCommandRepositoryProvider.overrideWith((Ref ref) {
        return InMemoryQuickCommandRepository();
      }),
      captureViewportLeaseServiceProvider.overrideWithValue(
        _FakeCaptureViewportLeaseService(),
      ),
      activeTerminalStreamingPortProvider.overrideWith(
        (Ref ref) =>
            streamingPort ??
            _TestSupervisorStreamingPort(ref: ref, client: client),
      ),
      if (connectionPort != null)
        activeTerminalConnectionPortProvider.overrideWith(
          (Ref ref) => connectionPort,
        ),
      activeTerminalForegroundServiceProvider.overrideWithValue(
        foregroundService ?? _TestTerminalForegroundService(),
      ),
      activeTerminalResumeRepositoryProvider.overrideWithValue(
        _TestTerminalResumeRepository(),
      ),
    ],
    child: MaterialApp(
      home: AppPrivacyGate(
        child: pushFromWorkspace
            ? _StreamingConsoleRouteHost(
                openMode: openMode,
                paneTarget: paneTarget,
              )
            : StreamingConsoleScreen(
                title: 'Shell',
                openMode: openMode,
                paneTarget: paneTarget,
              ),
      ),
    ),
  );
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

final class _TestSupervisorStreamingPort
    implements ActiveLiveTerminalStreamingPort {
  _TestSupervisorStreamingPort({required this.ref, required this.client}) {
    ref.onDispose(() {
      unawaited(_events.close());
    });
  }

  final Ref ref;
  final SshInteractiveClient? client;
  final StreamController<ActiveLiveTerminalStreamEvent> _events =
      StreamController<ActiveLiveTerminalStreamEvent>.broadcast();

  @override
  Stream<ActiveLiveTerminalStreamEvent> get events => _events.stream;

  @override
  Future<void> close() async {
    await ref.read(streamingTerminalProvider.notifier).closeExplicitly();
  }

  @override
  void handleLifecycle(AppLifecycleState state, {required bool keepAlive}) {
    ref
        .read(streamingTerminalProvider.notifier)
        .handleLifecycle(state, keepPaneLiveAlive: keepAlive);
  }

  @override
  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  ) async {
    final SshInteractiveClient? interactiveClient = client;
    if (interactiveClient == null) {
      return ActiveLiveTerminalStreamOpenResult.unavailable;
    }
    final ActiveLiveTerminalGrid? grid = intent.grid;
    final StreamingTerminalOpenOutcome outcome = await ref
        .read(streamingTerminalProvider.notifier)
        .openCommand(
          interactiveClient,
          TmuxCommands.attachPane(
            sessionId: intent.sessionId,
            paneId: intent.paneId,
            focus: intent.focus,
            fitToViewport: intent.fitToViewport,
          ),
          pty: grid == null
              ? const SshPtyConfig()
              : SshPtyConfig(cols: grid.columns, rows: grid.rows),
        );
    return switch (outcome.kind) {
      StreamingTerminalOpenOutcomeKind.opened =>
        ActiveLiveTerminalStreamOpenResult.opened,
      StreamingTerminalOpenOutcomeKind.failed =>
        ActiveLiveTerminalStreamOpenResult.failed,
      StreamingTerminalOpenOutcomeKind.interrupted =>
        ActiveLiveTerminalStreamOpenResult.unavailable,
    };
  }
}

final class _TestTerminalForegroundService
    implements TerminalForegroundService {
  _TestTerminalForegroundService({
    this.permission = TerminalForegroundServicePermissionStatus.unavailable,
  });

  TerminalForegroundServicePermissionStatus permission;
  int permissionRequests = 0;
  int starts = 0;
  int stops = 0;

  @override
  Stream<TerminalForegroundServiceEvent> get events => Stream.empty();

  @override
  Future<TerminalForegroundServicePermissionStatus> permissionStatus() {
    return Future<TerminalForegroundServicePermissionStatus>.value(permission);
  }

  @override
  Future<TerminalForegroundServicePermissionStatus>
  requestNotificationPermission() {
    permissionRequests += 1;
    permission = TerminalForegroundServicePermissionStatus.denied;
    return Future<TerminalForegroundServicePermissionStatus>.value(
      TerminalForegroundServicePermissionStatus.denied,
    );
  }

  @override
  Future<TerminalForegroundServiceCommandResult> start() {
    starts += 1;
    return Future<TerminalForegroundServiceCommandResult>.value(
      permission == TerminalForegroundServicePermissionStatus.granted
          ? TerminalForegroundServiceCommandResult.succeeded
          : TerminalForegroundServiceCommandResult.unavailable,
    );
  }

  @override
  Future<TerminalForegroundServiceCommandResult> stop() {
    stops += 1;
    return Future<TerminalForegroundServiceCommandResult>.value(
      TerminalForegroundServiceCommandResult.succeeded,
    );
  }
}

final class _GatedTerminalForegroundService
    implements TerminalForegroundService {
  _GatedTerminalForegroundService({
    required Iterable<FutureOr<TerminalForegroundServicePermissionStatus>>
    permissionResults,
  }) : _permissionResults =
           List<FutureOr<TerminalForegroundServicePermissionStatus>>.of(
             permissionResults,
           );

  final List<FutureOr<TerminalForegroundServicePermissionStatus>>
  _permissionResults;

  @override
  Stream<TerminalForegroundServiceEvent> get events => Stream.empty();

  @override
  Future<TerminalForegroundServicePermissionStatus> permissionStatus() {
    if (_permissionResults.isEmpty) {
      return Future<TerminalForegroundServicePermissionStatus>.value(
        TerminalForegroundServicePermissionStatus.denied,
      );
    }
    final FutureOr<TerminalForegroundServicePermissionStatus> next =
        _permissionResults.removeAt(0);
    return switch (next) {
      Future<TerminalForegroundServicePermissionStatus> future => future,
      TerminalForegroundServicePermissionStatus value =>
        Future<TerminalForegroundServicePermissionStatus>.value(value),
    };
  }

  @override
  Future<TerminalForegroundServicePermissionStatus>
  requestNotificationPermission() {
    return Future<TerminalForegroundServicePermissionStatus>.value(
      TerminalForegroundServicePermissionStatus.denied,
    );
  }

  @override
  Future<TerminalForegroundServiceCommandResult> start() {
    return Future<TerminalForegroundServiceCommandResult>.value(
      TerminalForegroundServiceCommandResult.unavailable,
    );
  }

  @override
  Future<TerminalForegroundServiceCommandResult> stop() {
    return Future<TerminalForegroundServiceCommandResult>.value(
      TerminalForegroundServiceCommandResult.succeeded,
    );
  }
}

final class _TestTerminalResumeRepository implements TerminalResumeRepository {
  @override
  Future<void> clear() async {}

  @override
  Future<TerminalResumeDescriptor?> load() async => null;

  @override
  Future<void> save(TerminalResumeDescriptor descriptor) async {}
}

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  _FakeDeviceAuthentication({
    this.authenticationResult = DeviceAuthenticationResult.authenticated,
    this.nextAuthentication,
  });

  DeviceAuthenticationResult authenticationResult;
  Future<DeviceAuthenticationResult> Function()? nextAuthentication;
  int authenticationCalls = 0;

  @override
  Future<DeviceAuthenticationResult> authenticate({required String reason}) {
    authenticationCalls += 1;
    final Future<DeviceAuthenticationResult> Function()? next =
        nextAuthentication;
    return next?.call() ??
        Future<DeviceAuthenticationResult>.value(authenticationResult);
  }

  @override
  Future<DeviceFingerprintEnrollmentResult> checkFingerprintEnrollment() {
    return Future<DeviceFingerprintEnrollmentResult>.value(
      DeviceFingerprintEnrollmentResult.enrolled,
    );
  }
}

final class _RecoveringStreamingPort
    implements ActiveLiveTerminalStreamingPort {
  int opens = 0;

  @override
  Stream<ActiveLiveTerminalStreamEvent> get events => Stream.empty();

  @override
  Future<void> close() async {}

  @override
  void handleLifecycle(AppLifecycleState state, {required bool keepAlive}) {}

  @override
  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  ) async {
    opens += 1;
    return opens == 1
        ? ActiveLiveTerminalStreamOpenResult.unavailable
        : ActiveLiveTerminalStreamOpenResult.opened;
  }
}

final class _GatedRecoveryStreamingPort
    implements ActiveLiveTerminalStreamingPort {
  int opens = 0;

  @override
  Stream<ActiveLiveTerminalStreamEvent> get events => Stream.empty();

  @override
  Future<void> close() async {}

  @override
  void handleLifecycle(AppLifecycleState state, {required bool keepAlive}) {}

  @override
  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  ) async {
    opens += 1;
    return opens < 3
        ? ActiveLiveTerminalStreamOpenResult.unavailable
        : ActiveLiveTerminalStreamOpenResult.opened;
  }
}

final class _GatedRecoveryConnectionPort
    implements ActiveLiveTerminalConnectionPort {
  final Completer<ActiveLiveTerminalConnectionRecoveryResult> _recovery =
      Completer<ActiveLiveTerminalConnectionRecoveryResult>();
  int recoveryCalls = 0;

  void completeRecovery() {
    if (!_recovery.isCompleted) {
      _recovery.complete(ActiveLiveTerminalConnectionRecoveryResult.recovered);
    }
  }

  @override
  Future<ActiveLiveTerminalConnectionRecoveryResult> recover(
    String profileReference,
  ) {
    recoveryCalls += 1;
    if (recoveryCalls == 1) {
      return Future<ActiveLiveTerminalConnectionRecoveryResult>.value(
        ActiveLiveTerminalConnectionRecoveryResult.failed,
      );
    }
    return _recovery.future;
  }
}

final class _AlwaysOpenStreamingPort
    implements ActiveLiveTerminalStreamingPort {
  int opens = 0;

  @override
  Stream<ActiveLiveTerminalStreamEvent> get events => Stream.empty();

  @override
  Future<void> close() async {}

  @override
  void handleLifecycle(AppLifecycleState state, {required bool keepAlive}) {}

  @override
  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  ) async {
    opens += 1;
    return ActiveLiveTerminalStreamOpenResult.opened;
  }
}

final class _FailingConnectionPort implements ActiveLiveTerminalConnectionPort {
  const _FailingConnectionPort();

  @override
  Future<ActiveLiveTerminalConnectionRecoveryResult> recover(
    String profileReference,
  ) {
    return Future<ActiveLiveTerminalConnectionRecoveryResult>.value(
      ActiveLiveTerminalConnectionRecoveryResult.failed,
    );
  }
}

class _StreamingConsoleRouteHost extends StatefulWidget {
  const _StreamingConsoleRouteHost({
    required this.openMode,
    required this.paneTarget,
  });

  final StreamingConsoleOpenMode openMode;
  final PaneConsoleLaunchTarget? paneTarget;

  @override
  State<_StreamingConsoleRouteHost> createState() =>
      _StreamingConsoleRouteHostState();
}

class _StreamingConsoleRouteHostState
    extends State<_StreamingConsoleRouteHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }

      unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => StreamingConsoleScreen(
              title: 'Shell',
              openMode: widget.openMode,
              paneTarget: widget.paneTarget,
            ),
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: Text('Workspace')));
  }
}

PaneConsoleLaunchTarget _paneTarget(String paneId) {
  return PaneConsoleLaunchTarget(
    paneId: paneId,
    sessionId: r'$0',
    sessionName: 'main',
    visibleLineCount: 32,
    display: const TmuxPaneTerminalDisplay(
      sessionLabel: 'main',
      windowLabel: 'Window 1: work',
      paneLabel: 'Pane 1',
    ),
    profileReference: 'connection-test',
  );
}

final class _GatedTerminalSettingsLoadRepository
    implements TerminalSettingsRepository {
  _GatedTerminalSettingsLoadRepository({
    required bool initialLivePaneFocus,
    required bool initialLivePaneFit,
  }) : _inner = InMemoryTerminalSettingsRepository(
         initialLivePaneFocus: initialLivePaneFocus,
         initialLivePaneFit: initialLivePaneFit,
       );

  final InMemoryTerminalSettingsRepository _inner;
  final Completer<void> _gate = Completer<void>();

  void completeLoad() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }

  @override
  Future<TerminalSettings> loadSettings() async {
    await _gate.future;
    return _inner.loadSettings();
  }

  @override
  Future<void> saveLivePaneFocus(bool enabled) {
    return _inner.saveLivePaneFocus(enabled);
  }

  @override
  Future<void> saveLivePaneFit(bool enabled) {
    return _inner.saveLivePaneFit(enabled);
  }

  @override
  Future<void> saveKeepScreenOn(bool enabled) {
    return _inner.saveKeepScreenOn(enabled);
  }

  @override
  Future<TerminalInputMode> loadInputMode() => _inner.loadInputMode();

  @override
  Future<void> saveInputMode(TerminalInputMode mode) {
    return _inner.saveInputMode(mode);
  }

  @override
  Future<void> saveCaptureLines(int captureLines) {
    return _inner.saveCaptureLines(captureLines);
  }

  @override
  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset) {
    return _inner.saveRefreshRate(preset);
  }

  @override
  Future<void> saveFontSize(TerminalFontSizePreset preset) {
    return _inner.saveFontSize(preset);
  }

  @override
  Future<void> saveEngine(TerminalEngine engine) {
    return _inner.saveEngine(engine);
  }
}

Widget _appFromClientProvider() {
  return ProviderScope(
    overrides: [
      activeInteractiveClientProvider.overrideWith((Ref ref) {
        return ref.watch(_mutableInteractiveClientProvider);
      }),
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return InMemoryTerminalSettingsRepository();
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
        child: StreamingConsoleScreen(
          title: 'Shell',
          openMode: StreamingConsoleOpenMode.plainShell,
        ),
      ),
    ),
  );
}

final NotifierProvider<
  _MutableInteractiveClientController,
  SshInteractiveClient?
>
_mutableInteractiveClientProvider =
    NotifierProvider<
      _MutableInteractiveClientController,
      SshInteractiveClient?
    >(_MutableInteractiveClientController.new);

final class _MutableInteractiveClientController
    extends Notifier<SshInteractiveClient?> {
  @override
  SshInteractiveClient? build() {
    return null;
  }

  void setClient(SshInteractiveClient? client) {
    state = client;
  }
}

final class _FakeInteractiveClient implements SshInteractiveClient {
  _FakeInteractiveClient({
    this.openError,
    List<_FakeShellSession> sessions = const <_FakeShellSession>[],
  }) : _queuedSessions = List<_FakeShellSession>.of(sessions);

  final Object? openError;
  final List<_FakeShellSession> _queuedSessions;
  final List<_FakeShellSession> openedSessions = <_FakeShellSession>[];
  final List<String> openedCommands = <String>[];
  final List<SshPtyConfig> openedCommandPtys = <SshPtyConfig>[];
  int shellOpens = 0;

  @override
  Future<SshShellSession> openShell({SshPtyConfig pty = const SshPtyConfig()}) {
    shellOpens += 1;
    final Object? error = openError;
    if (error != null) {
      return Future<SshShellSession>.error(error);
    }

    final _FakeShellSession session = _nextSession();
    openedSessions.add(session);
    return Future<SshShellSession>.value(session);
  }

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    openedCommands.add(command);
    openedCommandPtys.add(pty);
    final Object? error = openError;
    if (error != null) {
      return Future<SshShellSession>.error(error);
    }

    final _FakeShellSession session = _nextSession();
    openedSessions.add(session);
    return Future<SshShellSession>.value(session);
  }

  _FakeShellSession _nextSession() {
    if (_queuedSessions.isNotEmpty) {
      return _queuedSessions.removeAt(0);
    }

    return _FakeShellSession();
  }
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({
    required Iterable<FutureOr<SshExecOutput>> outputs,
    Iterable<String>? expectedCommands,
  }) : _outputs = List<FutureOr<SshExecOutput>>.of(outputs),
       _expectedCommands = expectedCommands == null
           ? null
           : List<String>.of(expectedCommands);

  final List<FutureOr<SshExecOutput>> _outputs;
  final List<String>? _expectedCommands;
  final List<String> commands = <String>[];

  int get remainingExpectedCommands => _expectedCommands?.length ?? 0;

  void enqueue(FutureOr<SshExecOutput> output) {
    _outputs.add(output);
  }

  @override
  Future<SshExecChannel> execute(String command) {
    return Future<SshExecChannel>.error(
      UnsupportedError('This test client only supports output execution.'),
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
    if (_outputs.isEmpty) {
      return Future<SshExecOutput>.error(
        StateError('Unexpected tmux history command.'),
      );
    }
    final FutureOr<SshExecOutput> output = _outputs.removeAt(0);
    return switch (output) {
      Future<SshExecOutput> future => future,
      SshExecOutput value => Future<SshExecOutput>.value(value),
    };
  }
}

String _historyQueryCommand() {
  return "tmux display-message -p -t '%3' "
      "'#{session_id}|#{pane_id}|#{pane_in_mode}'";
}

String _enterHistoryCommand(int lineCount) {
  return _targetCheckedHistoryCommand(
    expectedMode: 0,
    action:
        "tmux copy-mode -t '%3' && tmux send-keys -t '%3' "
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

SshExecOutput _successfulExecOutput([String stdout = '']) {
  return SshExecOutput(exitCode: 0, stdout: stdout, stderr: '');
}

SshExecOutput _failedExecOutput() {
  return SshExecOutput(exitCode: 1, stdout: '', stderr: '');
}

final class _FakeShellSession implements SshShellSession {
  _FakeShellSession({this.completeDoneOnClose = true});

  final StreamController<Uint8List> _outputController =
      StreamController<Uint8List>();
  final Completer<void> _doneCompleter = Completer<void>();
  final List<Uint8List> writes = <Uint8List>[];
  final List<(int, int)> resizes = <(int, int)>[];
  final bool completeDoneOnClose;
  bool closed = false;

  void emit(List<int> bytes) {
    if (_outputController.isClosed) {
      return;
    }
    _outputController.add(Uint8List.fromList(bytes));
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

  @override
  Future<void> close() async {
    closed = true;
    if (completeDoneOnClose) {
      await completeDone();
    }
  }

  void completeWrapper() {
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  Future<void> completeDone() async {
    completeWrapper();
    if (!_outputController.isClosed) {
      await _outputController.close();
    }
  }
}
