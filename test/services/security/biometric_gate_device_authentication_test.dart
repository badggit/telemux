import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/biometric_gate_device_authentication.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/device_authentication.dart';

// What these tests can and cannot prove: the mock handler below stands in for
// the native side, so every reply is decided here. They pin the ADAPTER's half
// of the pinned channel contract — the method names it sends, the argument it
// forwards, and the code -> enum mapping it applies. They cannot observe the
// native BiometricPrompt, so they prove nothing about the STRONG-only class
// enforcement, the gate key's cipher operation, or the native single-flight
// slot; those are owed device verification and Kotlin-side concerns.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    MethodChannelBiometricKey.channelName,
  );

  late List<MethodCall> calls;

  void setHandler(Future<Object?> Function(MethodCall call)? handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  BiometricGateDeviceAuthentication createGate({
    Duration timeout = const Duration(seconds: 60),
  }) {
    return BiometricGateDeviceAuthentication(
      channel: channel,
      operationTimeout: timeout,
    );
  }

  setUp(() {
    calls = <MethodCall>[];
  });

  tearDown(() {
    setHandler(null);
  });

  test('checkFingerprintEnrollment invokes gateEnrollment with no argument',
      () async {
    setHandler((MethodCall call) async {
      calls.add(call);
      return 'enrolled';
    });

    await createGate().checkFingerprintEnrollment();

    expect(calls.single.method, 'gateEnrollment');
    expect(calls.single.arguments, isNull);
  });

  // The adapter delegates the enrolment decision instead of computing it from a
  // list of available biometrics, which is what makes the check strong-aware:
  // only the native side knows whether a Class 3 credential is enrolled. This
  // test pins the delegation and the mapping, not the native class check.
  test('checkFingerprintEnrollment maps each native enrollment reply',
      () async {
    const Map<String, DeviceFingerprintEnrollmentResult> mapping =
        <String, DeviceFingerprintEnrollmentResult>{
      'enrolled': DeviceFingerprintEnrollmentResult.enrolled,
      'not_enrolled': DeviceFingerprintEnrollmentResult.notEnrolled,
      'unavailable': DeviceFingerprintEnrollmentResult.unavailable,
    };

    for (final MapEntry<String, DeviceFingerprintEnrollmentResult> entry
        in mapping.entries) {
      setHandler((MethodCall call) async => entry.key);

      expect(
        await createGate().checkFingerprintEnrollment(),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('checkFingerprintEnrollment maps an unknown reply to platformFailure',
      () async {
    setHandler((MethodCall call) async => 'weak_only');

    expect(
      await createGate().checkFingerprintEnrollment(),
      DeviceFingerprintEnrollmentResult.platformFailure,
    );
  });

  test('checkFingerprintEnrollment maps a PlatformException to platformFailure',
      () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'unavailable');
    });

    expect(
      await createGate().checkFingerprintEnrollment(),
      DeviceFingerprintEnrollmentResult.platformFailure,
    );
  });

  test('checkFingerprintEnrollment maps a missing handler to platformFailure',
      () async {
    setHandler(null);

    expect(
      await createGate().checkFingerprintEnrollment(),
      DeviceFingerprintEnrollmentResult.platformFailure,
    );
  });

  test('the default channel is the existing native biometric channel',
      () async {
    setHandler((MethodCall call) async {
      calls.add(call);
      return 'enrolled';
    });

    expect(
      await const BiometricGateDeviceAuthentication().checkFingerprintEnrollment(),
      DeviceFingerprintEnrollmentResult.enrolled,
    );
    expect(calls.single.method, 'gateEnrollment');
  });

  test('authenticate invokes authenticateGate with the reason and maps true',
      () async {
    setHandler((MethodCall call) async {
      calls.add(call);
      return true;
    });

    expect(
      await createGate().authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.authenticated,
    );
    expect(calls.single.method, 'authenticateGate');
    expect(calls.single.arguments, 'Unlock TeleMux');
  });

  test('authenticate maps each native error code to the matching result',
      () async {
    const Map<String, DeviceAuthenticationResult> mapping =
        <String, DeviceAuthenticationResult>{
      'auth_canceled': DeviceAuthenticationResult.cancelled,
      'lockout': DeviceAuthenticationResult.temporaryLockout,
      'lockout_permanent': DeviceAuthenticationResult.permanentLockout,
      'timeout': DeviceAuthenticationResult.timeout,
      'foreground_required': DeviceAuthenticationResult.unavailable,
      'auth_in_progress': DeviceAuthenticationResult.unavailable,
      'unavailable': DeviceAuthenticationResult.unavailable,
      'auth_failed': DeviceAuthenticationResult.platformFailure,
      'something_new': DeviceAuthenticationResult.platformFailure,
    };

    for (final MapEntry<String, DeviceAuthenticationResult> entry
        in mapping.entries) {
      setHandler((MethodCall call) async {
        throw PlatformException(code: entry.key);
      });

      expect(
        await createGate().authenticate(reason: 'Unlock TeleMux'),
        entry.value,
        reason: entry.key,
      );
    }
  });

  // Regression guard, not a feature: the public-plugin adapter this replaces
  // already told the two lockout states apart, and the app-lock surface shows a
  // different message for each. Folding them into a generic failure would lose
  // behaviour the app has today.
  test('authenticate keeps temporary and permanent lockout distinct', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'lockout');
    });
    expect(
      await createGate().authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.temporaryLockout,
    );

    setHandler((MethodCall call) async {
      throw PlatformException(code: 'lockout_permanent');
    });
    expect(
      await createGate().authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.permanentLockout,
    );
  });

  // Regression guard of the same class as the lockout one above. The
  // public-plugin adapter this replaces mapped its timeout code to timeout and
  // its no-enrolment / no-hardware / hardware-busy codes to unavailable.
  // Collapsing any of them into platformFailure would lose behaviour the app
  // has today: the app-lock surface reads timeout as "retry" and unavailable as
  // "this device cannot unlock", and platformFailure as neither.
  test('authenticate keeps native timeout and unavailable out of '
      'platformFailure', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'timeout');
    });
    expect(
      await createGate().authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.timeout,
    );

    // The native side folds ERROR_NO_BIOMETRICS, ERROR_HW_NOT_PRESENT and
    // ERROR_HW_UNAVAILABLE into this one code, so the adapter sees them alike.
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'unavailable');
    });
    expect(
      await createGate().authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.unavailable,
    );
  });

  test('authenticate maps a non-true reply to platformFailure', () async {
    for (final Object? reply in <Object?>[false, null]) {
      setHandler((MethodCall call) async => reply);

      expect(
        await createGate().authenticate(reason: 'Unlock TeleMux'),
        DeviceAuthenticationResult.platformFailure,
        reason: '$reply',
      );
    }
  });

  // Covers the Dart adapter only: it holds no single-flight state of its own,
  // so a busy reply leaves nothing behind that could fail the next call. The
  // native slot release that this mirrors is pinned in
  // android/app/src/test/kotlin/.../BiometricPromptCoordinatorTest.kt — the mock
  // handler here decides both outcomes, so this test cannot observe Kotlin
  // state.
  test('a busy reply leaves no state behind in the adapter', () async {
    setHandler((MethodCall call) async {
      calls.add(call);
      if (calls.length == 1) {
        throw PlatformException(code: 'auth_in_progress');
      }
      return true;
    });
    final BiometricGateDeviceAuthentication gate = createGate();

    expect(
      await gate.authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.unavailable,
    );
    expect(
      await gate.authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.authenticated,
    );
    expect(calls.length, 2);
  });

  // The result is an enum, so it structurally cannot carry the native message.
  // That is the point: what this pins is that the adapter maps to an enum
  // instead of rethrowing the PlatformException, whose own toString() would
  // hand the marker to every caller and crash reporter.
  test('a native failure message never reaches the caller', () async {
    const String marker = 'sensitive-marker-42';
    setHandler((MethodCall call) async {
      throw PlatformException(
        code: 'auth_failed',
        message: 'gate failed: $marker',
        details: marker,
      );
    });

    final DeviceAuthenticationResult result = await createGate().authenticate(
      reason: 'Unlock TeleMux',
    );

    expect(result, DeviceAuthenticationResult.platformFailure);
    expect(result.toString(), isNot(contains(marker)));
  });

  test('authenticate maps a native reply that never arrives to timeout',
      () async {
    final Completer<Object?> never = Completer<Object?>();
    setHandler((MethodCall call) => never.future);

    expect(
      await createGate(
        timeout: const Duration(milliseconds: 20),
      ).authenticate(reason: 'Unlock TeleMux'),
      DeviceAuthenticationResult.timeout,
    );
  });
}
