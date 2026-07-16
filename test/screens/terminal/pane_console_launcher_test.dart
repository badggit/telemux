import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/pane_console_launcher.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';

void main() {
  group('paneConsoleRoute', () {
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

    testWidgets('classic engine builds a pane console for the target', (
      WidgetTester tester,
    ) async {
      await _pushRoute(
        tester,
        paneConsoleRoute(TerminalEngine.classicCapture, target),
      );

      expect(find.byType(PaneConsoleScreen), findsOneWidget);
      expect(find.byType(StreamingConsoleScreen), findsNothing);
      final PaneConsoleScreen screen = tester.widget<PaneConsoleScreen>(
        find.byType(PaneConsoleScreen),
      );
      expect(screen.paneId, '%1');
      expect(screen.sessionId, r'$0');
      expect(screen.sessionName, 'main');
      expect(screen.display.sessionLabel, 'main');
      expect(screen.profileReference, 'connection-test');

      await _teardown(tester);
    });

    testWidgets(
      'live-stream engine builds a streaming console with the target',
      (WidgetTester tester) async {
        await _pushRoute(
          tester,
          paneConsoleRoute(TerminalEngine.liveStream, target),
        );

        expect(find.byType(StreamingConsoleScreen), findsOneWidget);
        expect(find.byType(PaneConsoleScreen), findsNothing);
        final StreamingConsoleScreen screen = tester
            .widget<StreamingConsoleScreen>(
              find.byType(StreamingConsoleScreen),
            );
        expect(screen.openMode, StreamingConsoleOpenMode.tmuxAttach);
        expect(screen.paneTarget, same(target));

        await _teardown(tester);
      },
    );

    test('streaming console defaults paneTarget to null when omitted', () {
      const StreamingConsoleScreen screen = StreamingConsoleScreen(
        title: 'Shell',
        openMode: StreamingConsoleOpenMode.plainShell,
      );

      expect(screen.paneTarget, isNull);
    });
  });
}

// Pumps a host that immediately pushes the route, then advances enough frames
// for the pushed console to mount (its post-frame open runs but never streams,
// since no client is wired).
Future<void> _pushRoute(WidgetTester tester, Route<void> route) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeInteractiveClientProvider.overrideWith((Ref ref) => null),
        terminalSettingsRepositoryProvider.overrideWith(
          (Ref ref) => InMemoryTerminalSettingsRepository(),
        ),
        quickCommandRepositoryProvider.overrideWith(
          (Ref ref) => InMemoryQuickCommandRepository(),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              return ElevatedButton(
                onPressed: () => Navigator.of(context).push<void>(route),
                child: const Text('go'),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('go'));
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

// Replaces the tree so any pushed console disposes its timers/session before the
// leak checker runs.
Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}
