import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/services/security/biometric_bound_sensitive_value_store.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/secret_envelope_codec.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';

// Facade over the native biometric-bound Keystore key. On non-biometric devices
// and in tests (no platform channel) status() resolves to unavailable. The
// decorated store below has no plaintext fallback: it fails closed there, since
// obtainDek raises rather than storing or returning an unencrypted secret.
final Provider<BiometricKeyChannel> biometricKeyChannelProvider =
    Provider<BiometricKeyChannel>((Ref ref) {
  return const MethodChannelBiometricKey();
});

// Resolves whether the device can biometric-bind secrets, for honest UI copy.
final FutureProvider<BiometricKeyAvailability> biometricAvailabilityProvider =
    FutureProvider<BiometricKeyAvailability>((Ref ref) {
  return ref.watch(biometricKeyChannelProvider).status();
});

// Owns the in-memory DEK for the session. Kept alive by the default Provider
// cache so a single fingerprint prompt is shared across every secret read/write
// until app-lock clears it. The wrapped-DEK store is the RAW secure store (never
// the decorated provider below) so resolving the DEK cannot recurse back into
// this decorator.
final Provider<BiometricDekManager> biometricDekManagerProvider =
    Provider<BiometricDekManager>((Ref ref) {
  return BiometricDekManager(
    channel: ref.watch(biometricKeyChannelProvider),
    wrappedDekStore: const FlutterSecureSensitiveValueStore(),
  );
});

// Single source of the SSH-secret store. Both the enrollment writers and the
// connect-time reader resolve their store from here, so the biometric-bound
// encryption decorator is layered in exactly one place and applies symmetrically
// to writes and reads. Decorating only one side would make connect read
// ciphertext it cannot decode and hand it to SSH as the secret.
final Provider<SensitiveValueStore> sensitiveValueStoreProvider =
    Provider<SensitiveValueStore>((Ref ref) {
  return BiometricBoundSensitiveValueStore(
    inner: const FlutterSecureSensitiveValueStore(),
    manager: ref.watch(biometricDekManagerProvider),
    codec: SecretEnvelopeCodec(),
  );
});
