import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/services/security/biometric_bound_sensitive_value_store.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';

void main() {
  group('sensitiveValueStoreProvider wiring', () {
    test('decorates the store with the biometric-bound layer', () {
      final ProviderContainer container = _container();
      addTearDown(container.dispose);

      final SensitiveValueStore store = container.read(
        sensitiveValueStoreProvider,
      );

      expect(store, isA<BiometricBoundSensitiveValueStore>());
    });

    test('keeps a single DEK manager instance across reads', () {
      final ProviderContainer container = _container();
      addTearDown(container.dispose);

      final BiometricDekManager first = container.read(
        biometricDekManagerProvider,
      );
      final BiometricDekManager second = container.read(
        biometricDekManagerProvider,
      );

      expect(identical(first, second), isTrue);
    });

    test('availability provider reflects the channel status', () async {
      final ProviderContainer container = _container(
        availability: BiometricKeyAvailability.available,
      );
      addTearDown(container.dispose);

      expect(
        await container.read(biometricAvailabilityProvider.future),
        BiometricKeyAvailability.available,
      );
    });
  });
}

ProviderContainer _container({
  BiometricKeyAvailability availability = BiometricKeyAvailability.unavailable,
}) {
  return ProviderContainer(
    overrides: [
      biometricKeyChannelProvider.overrideWithValue(
        _FakeBiometricKeyChannel(availability: availability),
      ),
    ],
  );
}

final class _FakeBiometricKeyChannel implements BiometricKeyChannel {
  _FakeBiometricKeyChannel({required this.availability});

  final BiometricKeyAvailability availability;

  @override
  Future<BiometricKeyAvailability> status() async => availability;

  @override
  Future<BiometricKeyProbe> probe() async => BiometricKeyProbe.valid;

  @override
  Future<Uint8List> wrap(Uint8List data) async => data;

  @override
  Future<Uint8List> unwrap(Uint8List blob) async => blob;

  @override
  Future<void> deleteKey() async {}
}
