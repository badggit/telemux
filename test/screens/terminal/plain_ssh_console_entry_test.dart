import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/screens/terminal/tmux_workspace_screen.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

void main() {
  group('TmuxWorkspaceScreen plain SSH console action', () {
    testWidgets(
      'enabled action pushes the plain streaming console when connected',
      (WidgetTester tester) async {
        final _FakeInteractiveClient client = _FakeInteractiveClient();

        await tester.pumpWidget(_appWithClient(client));
        await tester.pump();

        final Finder actionFinder =
            find.widgetWithIcon(IconButton, Icons.terminal);
        expect(actionFinder, findsOneWidget);
        expect(find.byTooltip('SSH shell'), findsOneWidget);
        expect(tester.widget<IconButton>(actionFinder).onPressed, isNotNull);
        // Nothing is pushed before the tap.
        expect(find.byType(StreamingConsoleScreen), findsNothing);

        await tester.tap(actionFinder);
        // Two frames: start the route transition and let the pushed screen mount
        // (its post-frame shell open runs but never streams — see the fake).
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(find.byType(StreamingConsoleScreen), findsOneWidget);
        final StreamingConsoleScreen pushed =
            tester.widget<StreamingConsoleScreen>(
          find.byType(StreamingConsoleScreen),
        );
        expect(pushed.title, 'SSH shell');
        expect(pushed.openMode, StreamingConsoleOpenMode.plainShell);
        // A standalone shell has no originating pane.
        expect(pushed.paneTarget, isNull);

        // Tear the tree down so the pushed console disposes its session and
        // resize timer before the framework runs its leak checks.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 20));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'action is disabled (onPressed null) when disconnected',
      (WidgetTester tester) async {
        await tester.pumpWidget(_appDisconnected());
        await tester.pump();

        final Finder actionFinder =
            find.widgetWithIcon(IconButton, Icons.terminal);
        expect(actionFinder, findsOneWidget);
        expect(tester.widget<IconButton>(actionFinder).onPressed, isNull);
      },
    );

    testWidgets(
      'tapping the disabled action does not push the streaming console',
      (WidgetTester tester) async {
        await tester.pumpWidget(_appDisconnected());
        await tester.pump();

        final Finder actionFinder =
            find.widgetWithIcon(IconButton, Icons.terminal);
        // A disabled IconButton ignores the tap; warnIfMissed is off because a
        // null onPressed leaves nothing to hit.
        await tester.tap(actionFinder, warnIfMissed: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(find.byType(StreamingConsoleScreen), findsNothing);
      },
    );
  });
}

// A connected workspace: the interactive client is present, so the app-bar
// action is enabled. The workspace tree itself stays disconnected (no exec
// client is wired) because this suite only exercises the console entry point.
// The settings/quick-command repositories are stubbed so the pushed console
// renders without touching platform channels.
Widget _appWithClient(SshInteractiveClient client) {
  return ProviderScope(
    overrides: [
      activeInteractiveClientProvider.overrideWith((Ref ref) => client),
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return InMemoryTerminalSettingsRepository();
      }),
      quickCommandRepositoryProvider.overrideWith((Ref ref) {
        return InMemoryQuickCommandRepository();
      }),
    ],
    child: const MaterialApp(home: TmuxWorkspaceScreen()),
  );
}

// No overrides: the default active connection is disconnected, so the
// interactive client provider is null and the action stays disabled.
Widget _appDisconnected() {
  return const ProviderScope(
    child: MaterialApp(home: TmuxWorkspaceScreen()),
  );
}

// The entry-point test asserts navigation, not live streaming, so opening a
// shell fails fast. That keeps the pushed console from wiring up a real stream
// (and any resource it would leak) while still proving the route was pushed.
final class _FakeInteractiveClient implements SshInteractiveClient {
  @override
  Future<SshShellSession> openShell({
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return Future<SshShellSession>.error(
      const SshInteractiveException(SshInteractiveFailureKind.ptyOpenFailed),
    );
  }

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return Future<SshShellSession>.error(UnimplementedError());
  }
}
