import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/app_authentication_settings.dart';
import 'package:telemux/services/security/biometric_gate_device_authentication.dart';
import 'package:telemux/services/security/device_authentication.dart';

final Provider<DeviceAuthentication> deviceAuthenticationProvider =
    Provider<DeviceAuthentication>((Ref ref) {
      return const BiometricGateDeviceAuthentication();
    });

final AsyncNotifierProvider<
  AppAuthenticationController,
  AppAuthenticationSettings
>
appAuthenticationProvider =
    AsyncNotifierProvider<
      AppAuthenticationController,
      AppAuthenticationSettings
    >(AppAuthenticationController.new);

final class AppAuthenticationController
    extends AsyncNotifier<AppAuthenticationSettings> {
  Future<DeviceAuthenticationResult>? _inFlightOperation;

  @override
  Future<AppAuthenticationSettings> build() async {
    final DeviceFingerprintEnrollmentResult enrollment =
        await _checkFingerprintEnrollment();
    return _settingsForEnrollment(enrollment);
  }

  Future<DeviceAuthenticationResult> revalidateEnrollment() {
    return _runSerialized(_revalidateEnrollment);
  }

  Future<DeviceAuthenticationResult> _revalidateEnrollment() async {
    final AppAuthenticationSettings current = state.value ?? await future;
    _setState(current.copyWith(isOperationInProgress: true));

    final DeviceFingerprintEnrollmentResult enrollment =
        await _checkFingerprintEnrollment();
    _setState(_settingsForEnrollment(enrollment, isOperationInProgress: false));
    return enrollment.asAuthenticationResult;
  }

  Future<DeviceFingerprintEnrollmentResult>
  _checkFingerprintEnrollment() async {
    try {
      return await ref
          .read(deviceAuthenticationProvider)
          .checkFingerprintEnrollment();
    } on Object {
      return DeviceFingerprintEnrollmentResult.platformFailure;
    }
  }

  AppAuthenticationSettings _settingsForEnrollment(
    DeviceFingerprintEnrollmentResult enrollment, {
    bool isOperationInProgress = false,
  }) {
    if (enrollment.isEnrolled) {
      return AppAuthenticationSettings(
        hasEnrolledFingerprint: true,
        status: AppAuthenticationStatus.ready,
        isOperationInProgress: isOperationInProgress,
      );
    }
    return AppAuthenticationSettings(
      hasEnrolledFingerprint: false,
      status: AppAuthenticationStatus.unavailable,
      lastAuthenticationResult: enrollment.asAuthenticationResult,
      isOperationInProgress: isOperationInProgress,
    );
  }

  Future<DeviceAuthenticationResult> _runSerialized(
    Future<DeviceAuthenticationResult> Function() operation,
  ) {
    final Future<DeviceAuthenticationResult>? activeOperation =
        _inFlightOperation;
    if (activeOperation != null) {
      return activeOperation;
    }

    late final Future<DeviceAuthenticationResult> startedOperation;
    startedOperation = operation().whenComplete(() {
      if (identical(_inFlightOperation, startedOperation)) {
        _inFlightOperation = null;
      }
    });
    _inFlightOperation = startedOperation;
    return startedOperation;
  }

  void _setState(AppAuthenticationSettings settings) {
    state = AsyncData<AppAuthenticationSettings>(settings);
  }
}

extension on DeviceFingerprintEnrollmentResult {
  bool get isEnrolled {
    return this == DeviceFingerprintEnrollmentResult.enrolled;
  }

  DeviceAuthenticationResult get asAuthenticationResult {
    return switch (this) {
      DeviceFingerprintEnrollmentResult.enrolled =>
        DeviceAuthenticationResult.authenticated,
      DeviceFingerprintEnrollmentResult.notEnrolled =>
        DeviceAuthenticationResult.unavailable,
      DeviceFingerprintEnrollmentResult.unavailable =>
        DeviceAuthenticationResult.unavailable,
      DeviceFingerprintEnrollmentResult.platformFailure =>
        DeviceAuthenticationResult.platformFailure,
    };
  }
}
