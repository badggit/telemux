import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/app.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/app_theme_provider.dart';
import 'package:telemux/services/settings/app_theme_repository.dart';
import 'package:telemux/services/security/device_authentication.dart';

void main() {
  testWidgets('places the privacy gate above the app navigator', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          deviceAuthenticationProvider.overrideWith(
            (Ref ref) => _FakeDeviceAuthentication(),
          ),
          appThemeRepositoryProvider.overrideWith(
            (Ref ref) => InMemoryAppThemeRepository(),
          ),
        ],
        child: const TeleMuxApp(home: Text('PRIVATE_NAVIGATOR_CONTENT_MARKER')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('PRIVATE_NAVIGATOR_CONTENT_MARKER'), findsOneWidget);
    expect(find.text('TeleMux is locked'), findsNothing);
  });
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
