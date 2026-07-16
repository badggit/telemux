import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/capture_viewport_provider.dart';
import 'package:telemux/providers/quick_commands_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/widgets/terminal/direct_input_field.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';

// Cross-widget regression: a scroll drag on the terminal (live mode on) must
// neither dismiss the live keyboard nor drop its keystroke capture. Kept as a
// permanent guard even though it currently passes — the follow/paused scroll
// listener and the live field live in separate subtrees, so no reparenting
// steals the field's focus.
void main() {
  const ValueKey<String> scrollKey = ValueKey<String>(
    'pane-terminal-view-scroll',
  );

  testWidgets(
    'a terminal scroll drag keeps the live field focused and streaming',
    (WidgetTester tester) async {
      final _FakeSshExecClient client = _scrollableClient();
      // Live mode on: the DirectInputField is mounted and autofocuses.
      final InMemoryTerminalSettingsRepository settings =
          InMemoryTerminalSettingsRepository(
            initialInputMode: TerminalInputMode.directKey,
          );

      await tester.pumpWidget(_app(client, repository: settings));
      await _flush(tester);

      expect(find.byType(DirectInputField), findsOneWidget);

      // Scope to the live field's editable: the terminal's SelectableText also
      // builds a (read-only) EditableText, so byType alone is ambiguous.
      final Finder liveEditable = find.descendant(
        of: find.byType(DirectInputField),
        matching: find.byType(EditableText),
      );

      // The autofocused live field holds focus before any interaction.
      expect(
        tester.widget<EditableText>(liveEditable).focusNode.hasFocus,
        isTrue,
      );

      // Drag the terminal up to read history (enters Paused).
      await tester.drag(find.byKey(scrollKey), const Offset(0, 240));
      await _flush(tester);

      // The scroll gesture must not dismiss the live keyboard.
      expect(
        tester.widget<EditableText>(liveEditable).focusNode.hasFocus,
        isTrue,
      );

      // A literal typed right after the drag still reaches the pane via the
      // direct `send-keys -l` path, proving capture was never dropped.
      await tester.enterText(find.byType(TextField), '​z');
      await _flush(tester);

      expect(
        client.execCommands.any(
          (String command) =>
              command.contains('send-keys') && command.contains('-l'),
        ),
        isTrue,
      );

      await _disposeScreen(tester);
    },
  );
}

Future<void> _disposeScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
}

Future<void> _flush(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump();
  }
}

Widget _app(
  SshExecClient client, {
  required InMemoryTerminalSettingsRepository repository,
}) {
  return ProviderScope(
    overrides: [
      tmuxWorkspaceExecClientProvider.overrideWith((Ref ref) => client),
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) => repository),
      quickCommandRepositoryProvider.overrideWith(
        (Ref ref) => InMemoryQuickCommandRepository(),
      ),
      deviceAuthenticationProvider.overrideWith(
        (Ref ref) => _FakeDeviceAuthentication(),
      ),
      captureViewportLeaseServiceProvider.overrideWithValue(
        _FakeCaptureViewportLeaseService(),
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

_FakeSshExecClient _scrollableClient() {
  final List<String> lines = List<String>.generate(
    300,
    (int index) => 'line-$index',
  );
  final String stdout = '${lines.join('\n')}\n';
  return _FakeSshExecClient(
    capture: TmuxCommands.capturePane(
      '%1',
      visibleLineCount: 32,
      lineLimit: TmuxCommands.paneConsoleLineLimit,
    ),
    stdout: stdout,
  );
}

SshExecOutput _output(String stdout) {
  return SshExecOutput(exitCode: 0, stdout: stdout, stderr: '');
}

final class _FakeSshExecClient implements SshExecClient {
  _FakeSshExecClient({required this.capture, required this.stdout});

  final String capture;
  final String stdout;
  final List<String> execCommands = <String>[];

  @override
  Future<SshExecChannel> execute(String command) async {
    execCommands.add(command);
    return _FakeSshExecChannel();
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) async {
    if (command == capture) {
      return _output(stdout);
    }
    return SshExecOutput(exitCode: 1, stdout: '', stderr: 'missing output');
  }
}

final class _FakeSshExecChannel implements SshExecChannel {
  bool stdinClosed = false;

  @override
  Future<void> writeStdin(List<int> bytes) async {}

  @override
  Future<void> closeStdin() async {
    stdinClosed = true;
  }

  @override
  Future<SshExecResult> wait({required Duration timeout}) async {
    return const SshExecResult(
      exitCode: 0,
      stdoutByteCount: 0,
      stderrByteCount: 0,
    );
  }

  @override
  Future<void> cancel() async {}
}
