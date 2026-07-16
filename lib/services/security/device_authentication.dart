import 'package:telemux/models/app_authentication_settings.dart';

export 'package:telemux/models/app_authentication_settings.dart'
    show DeviceAuthenticationResult, DeviceFingerprintEnrollmentResult;

abstract interface class DeviceAuthentication {
  Future<DeviceFingerprintEnrollmentResult> checkFingerprintEnrollment();

  Future<DeviceAuthenticationResult> authenticate({required String reason});
}
