import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';

void main() {
  group('AppPrivacyGate', () {
    testWidgets('keeps the child mounted and reveals it after authentication', (
      WidgetTester tester,
    ) async {
      final Completer<DeviceAuthenticationResult> prompt =
          Completer<DeviceAuthenticationResult>();
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
      final GlobalKey<_IdentityChildState> childKey =
          GlobalKey<_IdentityChildState>();

      await tester.pumpWidget(
        _app(
          authentication: authentication,
          child: _IdentityChild(key: childKey),
        ),
      );
      await tester.pump();

      expect(find.text('TeleMux is locked'), findsOneWidget);
      expect(childKey.currentState, isNotNull);
      final _IdentityChildState initialState = childKey.currentState!;
      expect(find.text('PRIVATE_CONTENT_MARKER'), findsOneWidget);

      prompt.complete(DeviceAuthenticationResult.authenticated);
      await tester.pumpAndSettle();

      expect(find.text('TeleMux is locked'), findsNothing);
      expect(childKey.currentState, same(initialState));
    });

    testWidgets('keeps content locked until authentication completes', (
      WidgetTester tester,
    ) async {
      final Completer<DeviceAuthenticationResult> prompt =
          Completer<DeviceAuthenticationResult>();
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);

      await tester.pumpWidget(
        _app(
          authentication: authentication,
          child: const Text('PRIVATE_CONTENT_MARKER'),
        ),
      );
      await tester.pump();

      expect(find.text('TeleMux is locked'), findsOneWidget);
      expect(find.text('PRIVATE_CONTENT_MARKER'), findsOneWidget);
      expect(authentication.authenticationCalls, 1);

      prompt.complete(DeviceAuthenticationResult.authenticated);
      await tester.pumpAndSettle();

      expect(find.text('TeleMux is locked'), findsNothing);
    });

    testWidgets('blocks secret semantics and calls exit only after a tap', (
      WidgetTester tester,
    ) async {
      int exits = 0;
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(
            authenticationResult: DeviceAuthenticationResult.cancelled,
          );
      final SemanticsHandle semantics = tester.ensureSemantics();

      await tester.pumpWidget(
        _app(
          authentication: authentication,
          onExit: () async {
            exits += 1;
          },
          child: Semantics(
            label: 'PRIVATE_SEMANTICS_MARKER',
            child: Text('PRIVATE_CONTENT_MARKER'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Authentication is required to continue.'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('PRIVATE_SEMANTICS_MARKER'), findsNothing);
      expect(exits, 0);

      await tester.tap(find.text('Exit'));
      await tester.pump();

      expect(exits, 1);
      semantics.dispose();
    });

    testWidgets('retries without exposing platform failure details', (
      WidgetTester tester,
    ) async {
      const String sensitiveMarker = 'PRIVATE_PLATFORM_FAILURE_MARKER';
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(
            nextAuthentication: () async {
              throw StateError(sensitiveMarker);
            },
          );

      await tester.pumpWidget(
        _app(
          authentication: authentication,
          child: const Text('PRIVATE_CONTENT_MARKER'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Retry'), findsOneWidget);
      expect(find.textContaining(sensitiveMarker), findsNothing);
    });

    testWidgets('relocks the mounted child until a resumed prompt succeeds', (
      WidgetTester tester,
    ) async {
      final Completer<DeviceAuthenticationResult> resumedPrompt =
          Completer<DeviceAuthenticationResult>();
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication();
      final GlobalKey<_IdentityChildState> childKey =
          GlobalKey<_IdentityChildState>();

      await tester.pumpWidget(
        _app(
          authentication: authentication,
          child: _IdentityChild(key: childKey),
        ),
      );
      await tester.pumpAndSettle();
      final _IdentityChildState initialState = childKey.currentState!;

      authentication.nextAuthentication = () => resumedPrompt.future;
      _driveLifecycle(tester, <AppLifecycleState>[
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
      ]);
      await tester.pumpAndSettle();
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(AppPrivacyGate)),
        listen: false,
      );
      expect(container.read(appLockProvider).status, AppLockStatus.locked);
      expect(childKey.currentState, same(initialState));

      _driveLifecycle(tester, <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await tester.pump();
      expect(authentication.authenticationCalls, 2);
      expect(find.text('TeleMux is locked'), findsOneWidget);

      resumedPrompt.complete(DeviceAuthenticationResult.authenticated);
      await tester.pumpAndSettle();
      expect(find.text('TeleMux is locked'), findsNothing);
      expect(childKey.currentState, same(initialState));
    });

    testWidgets('uses the same neutral controls for a lockout', (
      WidgetTester tester,
    ) async {
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(
            authenticationResult: DeviceAuthenticationResult.permanentLockout,
          );

      await tester.pumpWidget(
        _app(
          authentication: authentication,
          child: const Text('PRIVATE_CONTENT_MARKER'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Exit'), findsOneWidget);
      expect(find.textContaining('lockout'), findsNothing);
      expect(find.textContaining('permanent'), findsNothing);
    });
  });
}

void _driveLifecycle(WidgetTester tester, List<AppLifecycleState> states) {
  for (final AppLifecycleState state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

Widget _app({
  required DeviceAuthentication authentication,
  required Widget child,
  Future<void> Function()? onExit,
}) {
  return ProviderScope(
    overrides: [
      deviceAuthenticationProvider.overrideWith((Ref ref) => authentication),
    ],
    child: MaterialApp(
      home: AppPrivacyGate(onExit: onExit, child: child),
    ),
  );
}

final class _IdentityChild extends StatefulWidget {
  const _IdentityChild({super.key});

  @override
  State<_IdentityChild> createState() => _IdentityChildState();
}

final class _IdentityChildState extends State<_IdentityChild> {
  @override
  Widget build(BuildContext context) {
    return const Text('PRIVATE_CONTENT_MARKER');
  }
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
