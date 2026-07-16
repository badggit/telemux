import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/active_live_terminal_intent.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/active_terminal_supervisor_provider.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/terminal_resume_provider.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/platform/terminal_foreground_service.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';
import 'package:telemux/services/ssh/ssh_connection_lifecycle.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';
import 'package:telemux/widgets/security/authenticated_app_entry.dart';
import 'package:telemux/widgets/ssh/host_key_approval_sheet.dart';

void main() {
  testWidgets('does not read a resume descriptor before unlock', (
    WidgetTester tester,
  ) async {
    final Completer<DeviceAuthenticationResult> prompt =
        Completer<DeviceAuthenticationResult>();
    final _FakeTerminalResumeRepository resumes = _FakeTerminalResumeRepository(
      _descriptor(),
    );

    await tester.pumpWidget(
      _app(
        authentication: _FakeDeviceAuthentication(
          nextAuthentication: () {
            return prompt.future;
          },
        ),
        resumes: resumes,
        child: const Text('ENTRY_CONTENT'),
      ),
    );
    await tester.pump();

    expect(resumes.loadCalls, 0);
    expect(find.text('TeleMux is locked'), findsOneWidget);

    prompt.complete(DeviceAuthenticationResult.authenticated);
    await tester.pumpAndSettle();

    expect(resumes.loadCalls, 1);
    expect(
      find.byKey(const ValueKey<String>('terminal-resume-prompt')),
      findsOneWidget,
    );
    expect(find.textContaining('connection-opaque-marker'), findsNothing);
    expect(find.textContaining(r'$7'), findsNothing);
    expect(find.textContaining('%9'), findsNothing);
  });

  testWidgets(
    'declining a post-unlock resume offer clears it without network',
    (WidgetTester tester) async {
      final _FakeTerminalResumeRepository resumes =
          _FakeTerminalResumeRepository(_descriptor());

      await tester.pumpWidget(
        _app(
          authentication: _FakeDeviceAuthentication(),
          resumes: resumes,
          child: const Text('ENTRY_CONTENT'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('terminal-resume-decline')),
      );
      await tester.pumpAndSettle();

      expect(resumes.clearCalls, 1);
      expect(
        find.byKey(const ValueKey<String>('terminal-resume-prompt')),
        findsNothing,
      );
    },
  );

  testWidgets('a missing opaque profile clears the offer before connecting', (
    WidgetTester tester,
  ) async {
    final _FakeTerminalResumeRepository resumes = _FakeTerminalResumeRepository(
      _descriptor(),
    );

    await tester.pumpWidget(
      _app(authentication: _FakeDeviceAuthentication(), resumes: resumes),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-resume-confirm')),
    );
    await tester.pumpAndSettle();

    expect(resumes.clearCalls, 1);
    expect(
      find.byKey(const ValueKey<String>('terminal-resume-prompt')),
      findsNothing,
    );
  });

  testWidgets('accepted resume connects the exact opaque profile into Live', (
    WidgetTester tester,
  ) async {
    final _FakeTerminalResumeRepository resumes = _FakeTerminalResumeRepository(
      _descriptor(),
    );
    final _ProfileRepository profiles = _ProfileRepository(<ConnectionProfile>[
      const ConnectionProfile(
        id: 'connection-opaque-marker',
        displayName: 'Private profile label',
        host: '192.168.1.20',
        port: 22,
        username: 'private-user',
        authMethod: ConnectionProfileAuthMethod.password,
        credentialReference: 'credential-reference',
      ),
    ]);
    final _ConnectionStarter starter = _ConnectionStarter();

    await tester.pumpWidget(
      _app(
        authentication: _FakeDeviceAuthentication(),
        resumes: resumes,
        profiles: profiles,
        connectionStarter: starter,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-resume-confirm')),
    );
    await tester.pumpAndSettle();

    expect(starter.connectedProfileIds, <String>['connection-opaque-marker']);
    expect(find.byType(StreamingConsoleScreen), findsOneWidget);
    // The floating-console redesign dropped the top-bar title, so the privacy
    // guarantee is now simply that the private profile label never renders.
    expect(find.text('Private profile label'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('streaming-console-mode-toggle')),
      findsNothing,
    );
  });

  testWidgets('trusted host key resumes directly into Live after approval', (
    WidgetTester tester,
  ) async {
    final _FakeTerminalResumeRepository resumes = _FakeTerminalResumeRepository(
      _descriptor(),
    );
    final _ProfileRepository profiles = _ProfileRepository(<ConnectionProfile>[
      const ConnectionProfile(
        id: 'connection-opaque-marker',
        displayName: 'Private profile label',
        host: '192.168.1.20',
        port: 22,
        username: 'private-user',
        authMethod: ConnectionProfileAuthMethod.password,
        credentialReference: 'credential-reference',
      ),
    ]);
    final _HostKeyConnectionStarter starter = _HostKeyConnectionStarter();

    await tester.pumpWidget(
      _app(
        authentication: _FakeDeviceAuthentication(),
        resumes: resumes,
        profiles: profiles,
        connectionStarter: starter,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('terminal-resume-confirm')),
    );
    await tester.pumpAndSettle();

    final Finder hostKeySheet = find.byType(HostKeyApprovalSheet);
    expect(hostKeySheet, findsOneWidget);
    expect(
      find.descendant(
        of: hostKeySheet,
        matching: find.text('Host key approval required'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('terminal-resume-prompt')),
      findsNothing,
    );
    expect(starter.connectedProfileIds, <String>['connection-opaque-marker']);

    await tester.tap(
      find.descendant(of: hostKeySheet, matching: find.text('Trust host key')),
    );
    await tester.pumpAndSettle();

    expect(starter.acceptHostKeyCalls, 1);
    expect(starter.connectedProfileIds, <String>[
      'connection-opaque-marker',
      'connection-opaque-marker',
    ]);
    expect(find.byType(StreamingConsoleScreen), findsOneWidget);
    // The floating-console redesign dropped the top-bar title, so the privacy
    // guarantee is now simply that the private profile label never renders.
    expect(find.text('Private profile label'), findsNothing);
  });

  testWidgets('an active Live terminal suppresses resume after relock', (
    WidgetTester tester,
  ) async {
    final _FakeTerminalResumeRepository resumes = _FakeTerminalResumeRepository(
      null,
    );
    final _ActiveLiveStreamingPort stream = _ActiveLiveStreamingPort();
    final _ActiveLiveForegroundService foreground =
        _ActiveLiveForegroundService();

    await tester.pumpWidget(
      _app(
        authentication: _FakeDeviceAuthentication(),
        resumes: resumes,
        child: const Text('ENTRY_CONTENT'),
        liveStreamingPort: stream,
        foregroundService: foreground,
      ),
    );
    await tester.pumpAndSettle();

    expect(resumes.loadCalls, 1);
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(AuthenticatedAppEntry)),
      listen: false,
    );
    final ActiveTerminalSupervisorController supervisor = container.read(
      activeTerminalSupervisorProvider.notifier,
    );
    final ActiveLiveTerminalIntent intent = ActiveLiveTerminalIntent(
      profileReference: 'connection-opaque-marker',
      sessionId: r'$7',
      paneId: '%9',
    );

    await supervisor.openLive(intent);
    await tester.pumpAndSettle();
    expect(stream.opens, 1);

    await supervisor.handleLifecycle(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await supervisor.handleLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(resumes.loadCalls, 1);
    expect(
      find.byKey(const ValueKey<String>('terminal-resume-prompt')),
      findsNothing,
    );
    expect(stream.opens, 1);
    expect(supervisor.currentIntent, intent);
  });

  testWidgets('keeps the authenticated entry child across a later relock', (
    WidgetTester tester,
  ) async {
    final Completer<DeviceAuthenticationResult> initialPrompt =
        Completer<DeviceAuthenticationResult>();
    final Completer<DeviceAuthenticationResult> resumedPrompt =
        Completer<DeviceAuthenticationResult>();
    Future<DeviceAuthenticationResult> Function() activePrompt = () =>
        initialPrompt.future;
    final _FakeDeviceAuthentication authentication = _FakeDeviceAuthentication(
      nextAuthentication: () => activePrompt(),
    );
    final GlobalKey<_EntryIdentityState> childKey =
        GlobalKey<_EntryIdentityState>();

    await tester.pumpWidget(
      _app(
        authentication: authentication,
        resumes: _FakeTerminalResumeRepository(null),
        child: _EntryIdentity(key: childKey),
      ),
    );
    await tester.pump();
    initialPrompt.complete(DeviceAuthenticationResult.authenticated);
    await tester.pumpAndSettle();
    final _EntryIdentityState initialState = childKey.currentState!;

    activePrompt = () => resumedPrompt.future;
    _driveLifecycle(tester, <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await tester.pump();

    expect(find.text('TeleMux is locked'), findsOneWidget);
    expect(childKey.currentState, same(initialState));

    resumedPrompt.complete(DeviceAuthenticationResult.authenticated);
    await tester.pumpAndSettle();
    expect(find.text('TeleMux is locked'), findsNothing);
    expect(childKey.currentState, same(initialState));
  });
}

void _driveLifecycle(WidgetTester tester, List<AppLifecycleState> states) {
  for (final AppLifecycleState state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

Widget _app({
  required DeviceAuthentication authentication,
  required _FakeTerminalResumeRepository resumes,
  Widget? child,
  ConnectionProfileRepository? profiles,
  ConnectionSessionStarter? connectionStarter,
  ActiveLiveTerminalStreamingPort? liveStreamingPort,
  TerminalForegroundService? foregroundService,
}) {
  return ProviderScope(
    overrides: [
      deviceAuthenticationProvider.overrideWith((Ref ref) => authentication),
      terminalResumeRepositoryProvider.overrideWithValue(resumes),
      connectionProfileRepositoryProvider.overrideWith(
        (Ref ref) => profiles ?? InMemoryConnectionProfileRepository(),
      ),
      if (connectionStarter != null)
        activeConnectionStarterProvider.overrideWith(
          (Ref ref) => connectionStarter,
        ),
      if (liveStreamingPort != null)
        activeTerminalStreamingPortProvider.overrideWithValue(
          liveStreamingPort,
        ),
      if (foregroundService != null)
        activeTerminalForegroundServiceProvider.overrideWithValue(
          foregroundService,
        ),
    ],
    child: MaterialApp(
      home: AppPrivacyGate(child: AuthenticatedAppEntry(child: child)),
    ),
  );
}

TerminalResumeDescriptor _descriptor() {
  return TerminalResumeDescriptor(
    profileReference: 'connection-opaque-marker',
    sessionId: r'$7',
    paneId: '%9',
  );
}

final class _FakeTerminalResumeRepository implements TerminalResumeRepository {
  _FakeTerminalResumeRepository(this.descriptor);

  TerminalResumeDescriptor? descriptor;
  int loadCalls = 0;
  int clearCalls = 0;

  @override
  Future<void> clear() async {
    clearCalls += 1;
    descriptor = null;
  }

  @override
  Future<TerminalResumeDescriptor?> load() async {
    loadCalls += 1;
    return descriptor;
  }

  @override
  Future<void> save(TerminalResumeDescriptor descriptor) async {
    this.descriptor = descriptor;
  }
}

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  _FakeDeviceAuthentication({this.nextAuthentication});

  Future<DeviceAuthenticationResult> Function()? nextAuthentication;

  @override
  Future<DeviceAuthenticationResult> authenticate({required String reason}) {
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

final class _EntryIdentity extends StatefulWidget {
  const _EntryIdentity({super.key});

  @override
  State<_EntryIdentity> createState() => _EntryIdentityState();
}

final class _EntryIdentityState extends State<_EntryIdentity> {
  @override
  Widget build(BuildContext context) {
    return const Text('ENTRY_IDENTITY_MARKER');
  }
}

final class _ProfileRepository implements ConnectionProfileRepository {
  _ProfileRepository(this.profiles);

  final List<ConnectionProfile> profiles;

  @override
  Future<void> deleteProfile(String id) async {}

  @override
  Future<List<ConnectionProfile>> loadProfiles() async => profiles;

  @override
  Future<ConnectionProfile> saveDraft(ConnectionProfileDraft draft) {
    throw UnimplementedError();
  }
}

final class _ConnectionStarter implements ConnectionSessionStarter {
  final List<String> connectedProfileIds = <String>[];

  @override
  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  }) async {}

  @override
  Future<SshConnectionSession> connect(ConnectionProfile profile) async {
    connectedProfileIds.add(profile.id);
    return SshConnectionSession(_ConnectionBackend());
  }
}

final class _HostKeyConnectionStarter implements ConnectionSessionStarter {
  final List<String> connectedProfileIds = <String>[];
  var acceptHostKeyCalls = 0;
  var _trusted = false;

  @override
  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  }) async {
    acceptHostKeyCalls += 1;
    _trusted = true;
  }

  @override
  Future<SshConnectionSession> connect(ConnectionProfile profile) async {
    connectedProfileIds.add(profile.id);
    if (!_trusted) {
      throw const SshConnectionException(
        kind: SshConnectionFailureKind.hostKeyNeedsApproval,
        hostKey: SshObservedHostKey(
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:opaque-fingerprint',
        ),
      );
    }
    return SshConnectionSession(_ConnectionBackend());
  }
}

final class _ActiveLiveStreamingPort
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

final class _ActiveLiveForegroundService implements TerminalForegroundService {
  @override
  Stream<TerminalForegroundServiceEvent> get events => Stream.empty();

  @override
  Future<TerminalForegroundServicePermissionStatus> permissionStatus() {
    return Future<TerminalForegroundServicePermissionStatus>.value(
      TerminalForegroundServicePermissionStatus.granted,
    );
  }

  @override
  Future<TerminalForegroundServicePermissionStatus>
  requestNotificationPermission() {
    return Future<TerminalForegroundServicePermissionStatus>.value(
      TerminalForegroundServicePermissionStatus.granted,
    );
  }

  @override
  Future<TerminalForegroundServiceCommandResult> start() {
    return Future<TerminalForegroundServiceCommandResult>.value(
      TerminalForegroundServiceCommandResult.succeeded,
    );
  }

  @override
  Future<TerminalForegroundServiceCommandResult> stop() {
    return Future<TerminalForegroundServiceCommandResult>.value(
      TerminalForegroundServiceCommandResult.succeeded,
    );
  }
}

final class _ConnectionBackend implements SshBackendConnection {
  @override
  Future<void> get authenticated async {}

  @override
  SshExecClient get execClient => _ExecClient();

  @override
  SshInteractiveClient get interactiveClient => _InteractiveClient();

  @override
  Future<void> close() async {}
}

final class _ExecClient implements SshExecClient {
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
  }) {
    return Future<SshExecOutput>.value(
      SshExecOutput(exitCode: 1, stdout: '', stderr: ''),
    );
  }
}

final class _InteractiveClient implements SshInteractiveClient {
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
