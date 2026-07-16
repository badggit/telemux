import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/app_authentication_settings.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/services/security/device_authentication.dart';

void main() {
  group('AppAuthenticationController', () {
    test(
      'requires enrolled biometrics before app access can be unlocked',
      () async {
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);

        final AppAuthenticationSettings settings = await container.read(
          appAuthenticationProvider.future,
        );

        expect(settings.status, AppAuthenticationStatus.ready);
        expect(settings.hasEnrolledFingerprint, isTrue);
        expect(authentication.authenticationCalls, 0);
      },
    );

    test(
      'fails closed without prompting when no biometric is enrolled',
      () async {
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(
              enrollment: DeviceFingerprintEnrollmentResult.notEnrolled,
            );
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);

        final AppAuthenticationSettings settings = await container.read(
          appAuthenticationProvider.future,
        );

        expect(settings.status, AppAuthenticationStatus.unavailable);
        expect(settings.hasEnrolledFingerprint, isFalse);
        expect(
          settings.lastAuthenticationResult,
          DeviceAuthenticationResult.unavailable,
        );
        expect(authentication.authenticationCalls, 0);
      },
    );

    test(
      'fails closed without prompting when enrollment verification fails',
      () async {
        const String sensitiveMarker = 'PRIVATE_INITIAL_ENROLLMENT_MARKER';
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication(
              nextEnrollment: () async {
                throw StateError(sensitiveMarker);
              },
            );
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);

        final AppAuthenticationSettings settings = await container.read(
          appAuthenticationProvider.future,
        );

        expect(settings.status, AppAuthenticationStatus.unavailable);
        expect(
          settings.lastAuthenticationResult,
          DeviceAuthenticationResult.platformFailure,
        );
        expect(authentication.authenticationCalls, 0);
        expect(settings.toString(), isNot(contains(sensitiveMarker)));
      },
    );

    test('revalidation cannot relax the mandatory policy', () async {
      final _FakeDeviceAuthentication authentication =
          _FakeDeviceAuthentication();
      final ProviderContainer container = _container(authentication);
      addTearDown(container.dispose);

      await container.read(appAuthenticationProvider.future);
      authentication.enrollment = DeviceFingerprintEnrollmentResult.notEnrolled;

      final DeviceAuthenticationResult result = await container
          .read(appAuthenticationProvider.notifier)
          .revalidateEnrollment();
      final AppAuthenticationSettings settings = container
          .read(appAuthenticationProvider)
          .value!;

      expect(result, DeviceAuthenticationResult.unavailable);
      expect(settings.status, AppAuthenticationStatus.unavailable);
      expect(settings.hasEnrolledFingerprint, isFalse);
      expect(authentication.authenticationCalls, 0);
    });

    test(
      'revalidation keeps platform failures sanitized and fail closed',
      () async {
        const String sensitiveMarker = 'PRIVATE_REVALIDATE_ENROLLMENT_MARKER';
        final _FakeDeviceAuthentication authentication =
            _FakeDeviceAuthentication();
        final ProviderContainer container = _container(authentication);
        addTearDown(container.dispose);

        await container.read(appAuthenticationProvider.future);
        authentication.nextEnrollment = () async {
          throw StateError(sensitiveMarker);
        };

        final DeviceAuthenticationResult result = await container
            .read(appAuthenticationProvider.notifier)
            .revalidateEnrollment();
        final AppAuthenticationSettings settings = container
            .read(appAuthenticationProvider)
            .value!;

        expect(result, DeviceAuthenticationResult.platformFailure);
        expect(settings.status, AppAuthenticationStatus.unavailable);
        expect(authentication.authenticationCalls, 0);
        expect(settings.toString(), isNot(contains(sensitiveMarker)));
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

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  _FakeDeviceAuthentication({
    this.enrollment = DeviceFingerprintEnrollmentResult.enrolled,
    this.nextEnrollment,
  });

  DeviceFingerprintEnrollmentResult enrollment;
  Future<DeviceFingerprintEnrollmentResult> Function()? nextEnrollment;
  int authenticationCalls = 0;

  @override
  Future<DeviceAuthenticationResult> authenticate({required String reason}) {
    authenticationCalls += 1;
    return Future<DeviceAuthenticationResult>.value(
      DeviceAuthenticationResult.authenticated,
    );
  }

  @override
  Future<DeviceFingerprintEnrollmentResult> checkFingerprintEnrollment() async {
    final Future<DeviceFingerprintEnrollmentResult> Function()? next =
        nextEnrollment;
    if (next != null) {
      return next();
    }
    return enrollment;
  }
}
