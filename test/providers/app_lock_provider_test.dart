import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/services/security/device_authentication.dart';

void main() {
  group('AppLockController', () {
    test('keeps the cold start opaque until authentication succeeds', () async {
      final Completer<DeviceAuthenticationResult> prompt =
          Completer<DeviceAuthenticationResult>();
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
      final ProviderContainer container = _container(authentication);
      addTearDown(container.dispose);

      final AppLockController controller = container.read(
        appLockProvider.notifier,
      );
      final Future<void> initialization = controller.initialize();
      await _flush();

      expect(
        container.read(appLockProvider).status,
        AppLockStatus.authenticating,
      );
      expect(authentication.authenticationCalls, 1);

      prompt.complete(DeviceAuthenticationResult.authenticated);
      await initialization;

      expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
    });

    test('requires authentication when biometrics are available', () async {
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication();
      final ProviderContainer container = _container(authentication);
      addTearDown(container.dispose);

      await container.read(appLockProvider.notifier).initialize();

      expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      expect(authentication.authenticationCalls, 1);
    });

    test(
      'relocks only after a real background and resume transition',
      () async {
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        await controller.initialize();
        expect(authentication.authenticationCalls, 1);

        controller.handleLifecycle(AppLifecycleState.inactive);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();
        expect(authentication.authenticationCalls, 1);

        controller.handleLifecycle(AppLifecycleState.hidden);
        expect(container.read(appLockProvider).status, AppLockStatus.locked);
        controller.handleLifecycle(AppLifecycleState.paused);
        controller.handleLifecycle(AppLifecycleState.resumed);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();
        expect(authentication.authenticationCalls, 2);
        expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      },
    );

    test('treats a paused-only transition as a real background', () async {
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication();
      final ProviderContainer container = _container(authentication);
      addTearDown(container.dispose);
      final AppLockController controller = container.read(
        appLockProvider.notifier,
      );

      await controller.initialize();
      controller.handleLifecycle(AppLifecycleState.paused);

      expect(container.read(appLockProvider).status, AppLockStatus.locked);
      controller.handleLifecycle(AppLifecycleState.resumed);
      await _flush();

      expect(authentication.authenticationCalls, 2);
      expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
    });

    test(
      'treats detached as a real background without duplicate unlock prompts',
      () async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        await controller.initialize();
        authentication.nextAuthentication = () => prompt.future;

        controller.handleLifecycle(AppLifecycleState.detached);
        expect(container.read(appLockProvider).status, AppLockStatus.locked);

        controller.handleLifecycle(AppLifecycleState.resumed);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();

        expect(authentication.authenticationCalls, 2);
        expect(
          container.read(appLockProvider).status,
          AppLockStatus.authenticating,
        );

        prompt.complete(DeviceAuthenticationResult.cancelled);
        await _flush();

        expect(container.read(appLockProvider).status, AppLockStatus.failed);
        expect(authentication.authenticationCalls, 2);

        authentication.nextAuthentication = null;
        await controller.retry();

        expect(authentication.authenticationCalls, 3);
        expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      },
    );

    test(
      'coalesces prompt and retry requests while a prompt is active',
      () async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        final Future<void> first = controller.initialize();
        await _flush();
        final Future<void> second = controller.retry();

        expect(authentication.authenticationCalls, 1);
        expect(identical(first, second), isTrue);

        prompt.complete(DeviceAuthenticationResult.cancelled);
        await first;

        expect(container.read(appLockProvider).status, AppLockStatus.failed);
      },
    );

    test(
      'continues one in-flight platform prompt across a background return',
      () async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        final Future<void> initialization = controller.initialize();
        await _flush();
        controller.handleLifecycle(AppLifecycleState.hidden);
        expect(container.read(appLockProvider).status, AppLockStatus.locked);

        controller.handleLifecycle(AppLifecycleState.paused);
        controller.handleLifecycle(AppLifecycleState.resumed);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();
        expect(authentication.authenticationCalls, 1);

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await initialization;
        expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      },
    );

    test(
      'does not reveal content when an interrupted prompt completes in background',
      () async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(nextAuthentication: () => prompt.future);
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        final Future<void> initialization = controller.initialize();
        await _flush();
        controller.handleLifecycle(AppLifecycleState.hidden);
        prompt.complete(DeviceAuthenticationResult.authenticated);
        await initialization;

        expect(container.read(appLockProvider).status, AppLockStatus.locked);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();
        expect(authentication.authenticationCalls, 2);
      },
    );

    test('keeps a generic failed state for rejected authentication', () async {
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication(
            authenticationResult: DeviceAuthenticationResult.temporaryLockout,
          );
      final ProviderContainer container = _container(authentication);
      addTearDown(container.dispose);

      await container.read(appLockProvider.notifier).initialize();

      final AppLockState state = container.read(appLockProvider);
      expect(state.status, AppLockStatus.failed);
      expect(
        state.lastAuthenticationResult,
        DeviceAuthenticationResult.temporaryLockout,
      );
    });

    test(
      'retries a failed prompt without reinitializing the child policy',
      () async {
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(
              authenticationResult: DeviceAuthenticationResult.cancelled,
            );
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        await controller.initialize();
        expect(container.read(appLockProvider).status, AppLockStatus.failed);

        authentication.authenticationResult =
            DeviceAuthenticationResult.authenticated;
        await controller.retry();

        expect(authentication.authenticationCalls, 2);
        expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      },
    );

    test(
      'refreshes enrollment before retry after biometric setup changes',
      () async {
        final Completer<DeviceAuthenticationResult> prompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(
              enrollment: DeviceFingerprintEnrollmentResult.notEnrolled,
              nextAuthentication: () => prompt.future,
            );
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        await controller.initialize();
        expect(container.read(appLockProvider).status, AppLockStatus.failed);
        expect(authentication.authenticationCalls, isZero);

        authentication.enrollment = DeviceFingerprintEnrollmentResult.enrolled;
        final Future<void> retry = controller.retry();
        await _flush();
        expect(authentication.checkEnrollmentCalls, 2);
        expect(authentication.authenticationCalls, 1);
        expect(
          container.read(appLockProvider).status,
          AppLockStatus.authenticating,
        );

        prompt.complete(DeviceAuthenticationResult.authenticated);
        await retry;
        expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      },
    );

    test(
      'refreshes enrollment before a resumed prompt and fails closed',
      () async {
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(
              enrollment: DeviceFingerprintEnrollmentResult.notEnrolled,
            );
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        await controller.initialize();
        authentication.enrollment =
            DeviceFingerprintEnrollmentResult.platformFailure;
        controller.handleLifecycle(AppLifecycleState.hidden);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();

        final AppLockState state = container.read(appLockProvider);
        expect(authentication.checkEnrollmentCalls, 2);
        expect(authentication.authenticationCalls, isZero);
        expect(state.status, AppLockStatus.failed);
        expect(
          state.lastAuthenticationResult,
          DeviceAuthenticationResult.platformFailure,
        );
      },
    );

    test(
      'does not start a stale prompt after backgrounding during enrollment refresh',
      () async {
        final Completer<DeviceFingerprintEnrollmentResult> refresh =
            Completer<DeviceFingerprintEnrollmentResult>();
        final Completer<DeviceAuthenticationResult> resumedPrompt =
            Completer<DeviceAuthenticationResult>();
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);
        final AppLockController controller = container.read(
          appLockProvider.notifier,
        );

        await controller.initialize();
        expect(authentication.authenticationCalls, 1);

        authentication.nextEnrollment = () => refresh.future;
        controller.handleLifecycle(AppLifecycleState.hidden);
        controller.handleLifecycle(AppLifecycleState.resumed);
        await _flush();
        expect(authentication.checkEnrollmentCalls, 2);
        expect(authentication.authenticationCalls, 1);

        controller.handleLifecycle(AppLifecycleState.paused);
        controller.handleLifecycle(AppLifecycleState.resumed);
        authentication.nextEnrollment = null;
        authentication.nextAuthentication = () => resumedPrompt.future;
        refresh.complete(DeviceFingerprintEnrollmentResult.enrolled);
        await _flush();
        await _flush();
        await _flush();

        expect(authentication.checkEnrollmentCalls, 3);
        expect(authentication.authenticationCalls, 2);
        expect(
          container.read(appLockProvider).status,
          AppLockStatus.authenticating,
        );

        resumedPrompt.complete(DeviceAuthenticationResult.authenticated);
        await _flush();
        expect(container.read(appLockProvider).status, AppLockStatus.unlocked);
      },
    );
  });
}

ProviderContainer _container(DeviceAuthentication authentication) {
  return ProviderContainer(
    overrides: [
      deviceAuthenticationProvider.overrideWith((Ref ref) => authentication),
    ],
  );
}

Future<void> _flush() {
  return Future<void>.delayed(Duration.zero);
}

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  _FakeDeviceAuthentication({
    this.authenticationResult = DeviceAuthenticationResult.authenticated,
    this.nextAuthentication,
    this.enrollment = DeviceFingerprintEnrollmentResult.enrolled,
  });

  DeviceAuthenticationResult authenticationResult;
  Future<DeviceAuthenticationResult> Function()? nextAuthentication;
  Future<DeviceFingerprintEnrollmentResult> Function()? nextEnrollment;
  DeviceFingerprintEnrollmentResult enrollment;
  int authenticationCalls = 0;
  int checkEnrollmentCalls = 0;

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
    checkEnrollmentCalls += 1;
    final Future<DeviceFingerprintEnrollmentResult> Function()? next =
        nextEnrollment;
    return next?.call() ??
        Future<DeviceFingerprintEnrollmentResult>.value(enrollment);
  }
}
