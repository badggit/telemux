import 'dart:async';

import 'package:flutter/services.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/device_authentication.dart';

// Dart facade over the native Class 3 (STRONG) app-lock gate. Both the
// enrollment pre-check and the prompt are decided natively: only the native
// side can ask for a STRONG-only credential and back the prompt with a cipher
// operation, so this adapter must not re-derive either answer locally — that
// local derivation is exactly how a Class 2 enrolment used to pass the gate.
// Maps the pinned native codes to typed results and bounds the prompt with a
// timeout so a lost native reply can never wedge a caller. Results are enums
// only; native error text never reaches the caller.
final class BiometricGateDeviceAuthentication implements DeviceAuthentication {
  const BiometricGateDeviceAuthentication({
    this._channel = const MethodChannel(MethodChannelBiometricKey.channelName),
    this._operationTimeout = const Duration(seconds: 60),
  });

  final MethodChannel _channel;
  final Duration _operationTimeout;

  @override
  Future<DeviceFingerprintEnrollmentResult> checkFingerprintEnrollment() async {
    try {
      final String? status = await _channel.invokeMethod<String>(
        'gateEnrollment',
      );
      return switch (status) {
        'enrolled' => DeviceFingerprintEnrollmentResult.enrolled,
        'not_enrolled' => DeviceFingerprintEnrollmentResult.notEnrolled,
        'unavailable' => DeviceFingerprintEnrollmentResult.unavailable,
        _ => DeviceFingerprintEnrollmentResult.platformFailure,
      };
    } on Object {
      return DeviceFingerprintEnrollmentResult.platformFailure;
    }
  }

  @override
  Future<DeviceAuthenticationResult> authenticate({
    required String reason,
  }) async {
    try {
      final bool? authenticated = await _channel
          .invokeMethod<bool>('authenticateGate', reason)
          .timeout(_operationTimeout);
      return authenticated == true
          ? DeviceAuthenticationResult.authenticated
          : DeviceAuthenticationResult.platformFailure;
    } on TimeoutException {
      return DeviceAuthenticationResult.timeout;
    } on PlatformException catch (exception) {
      return _resultForCode(exception.code);
    } on Object {
      return DeviceAuthenticationResult.platformFailure;
    }
  }

  static DeviceAuthenticationResult _resultForCode(String code) {
    return switch (code) {
      'auth_canceled' => DeviceAuthenticationResult.cancelled,
      // Kept distinct because the app-lock surface tells the user something
      // different for each: temporary lockout clears itself, permanent lockout
      // needs a device-credential unlock first.
      'lockout' => DeviceAuthenticationResult.temporaryLockout,
      'lockout_permanent' => DeviceAuthenticationResult.permanentLockout,
      // The native prompt gave up waiting. Distinct from the adapter's own
      // TimeoutException below, but the caller cannot act on the difference.
      'timeout' => DeviceAuthenticationResult.timeout,
      // The prompt never ran: no foreground activity, another prompt owner
      // holds the native single-flight slot, no STRONG credential is usable, or
      // the sensor is missing or busy.
      'foreground_required' ||
      'auth_in_progress' ||
      'unavailable' =>
        DeviceAuthenticationResult.unavailable,
      _ => DeviceAuthenticationResult.platformFailure,
    };
  }
}
