import 'biometric_dek_manager.dart';
import 'secret_envelope_codec.dart';
import 'sensitive_value_store.dart';

// Decorates an inner secure store so SSH secrets are always stored as
// biometric-bound AES-GCM envelopes. There is no plaintext or legacy path: reads
// require a well-formed envelope and fail closed on anything else, and writes
// always encrypt — obtaining the data key raises (rather than storing plaintext)
// when no usable strong biometric is available.
final class BiometricBoundSensitiveValueStore implements SensitiveValueStore {
  BiometricBoundSensitiveValueStore({
    required this._inner,
    required this._manager,
    SecretEnvelopeCodec? codec,
  }) : _codec = codec ?? SecretEnvelopeCodec();

  final SensitiveValueStore _inner;
  final BiometricDekManager _manager;
  final SecretEnvelopeCodec _codec;

  @override
  Future<String?> read(String key) async {
    final String? raw = await _inner.read(key);
    if (raw == null) {
      return null;
    }
    if (!_codec.isEnvelope(raw)) {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.malformed,
      );
    }
    // A retired-scheme blob is discarded before obtainDek(): deleting it must
    // not cost the user a fingerprint prompt, and leaving it stored would keep
    // live ciphertext of a secret we declared retired. The caller sees
    // supersededScheme (re-enter), not null (nothing was stored).
    if (_codec.isSupersededScheme(raw)) {
      await _inner.delete(key);
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.supersededScheme,
      );
    }
    final List<int> dek = await _manager.obtainDek();
    return _codec.open(raw, key, dek);
  }

  @override
  Future<void> write(String key, String value) async {
    final List<int> dek = await _manager.obtainDek();
    final String envelope = await _codec.seal(value, key, dek);
    await _inner.write(key, envelope);
  }

  @override
  Future<void> delete(String key) {
    return _inner.delete(key);
  }
}
