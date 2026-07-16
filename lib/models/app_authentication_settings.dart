enum DeviceAuthenticationResult {
  authenticated,
  cancelled,
  timeout,
  temporaryLockout,
  permanentLockout,
  unavailable,
  platformFailure,
}

enum DeviceFingerprintEnrollmentResult {
  enrolled,
  notEnrolled,
  unavailable,
  platformFailure,
}

enum AppAuthenticationStatus { ready, unavailable }

final class AppAuthenticationSettings {
  const AppAuthenticationSettings({
    required this.hasEnrolledFingerprint,
    required this.status,
    this.lastAuthenticationResult,
    this.isOperationInProgress = false,
  });

  final bool hasEnrolledFingerprint;
  final AppAuthenticationStatus status;
  final DeviceAuthenticationResult? lastAuthenticationResult;
  final bool isOperationInProgress;

  AppAuthenticationSettings copyWith({
    bool? hasEnrolledFingerprint,
    AppAuthenticationStatus? status,
    DeviceAuthenticationResult? lastAuthenticationResult,
    bool clearLastAuthenticationResult = false,
    bool? isOperationInProgress,
  }) {
    return AppAuthenticationSettings(
      hasEnrolledFingerprint:
          hasEnrolledFingerprint ?? this.hasEnrolledFingerprint,
      status: status ?? this.status,
      lastAuthenticationResult: clearLastAuthenticationResult
          ? null
          : lastAuthenticationResult ?? this.lastAuthenticationResult,
      isOperationInProgress:
          isOperationInProgress ?? this.isOperationInProgress,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is AppAuthenticationSettings &&
        other.hasEnrolledFingerprint == hasEnrolledFingerprint &&
        other.status == status &&
        other.lastAuthenticationResult == lastAuthenticationResult &&
        other.isOperationInProgress == isOperationInProgress;
  }

  @override
  int get hashCode {
    return Object.hash(
      hasEnrolledFingerprint,
      status,
      lastAuthenticationResult,
      isOperationInProgress,
    );
  }
}
