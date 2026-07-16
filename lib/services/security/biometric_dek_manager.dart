import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'biometric_key_channel.dart';
import 'sensitive_value_store.dart';

typedef RandomDekGenerator = List<int> Function();

// Result of probing whether the persisted DEK is still recoverable, without any
// biometric prompt. `noStoredData` means nothing was ever saved, so there is
// nothing to lose; the other cases mirror the native probe of the KEK.
enum DekInvalidationProbe { noStoredData, valid, invalidated, missing, unavailable }

// Owns the data-encryption key (DEK) that the envelope codec uses. The DEK is
// wrapped by the native biometric-bound Keystore key and persisted as base64 in
// the raw secure store; unwrapping it triggers the system fingerprint prompt.
// obtainDek is single-flight so concurrent callers share one prompt.
final class BiometricDekManager {
  BiometricDekManager({
    required this._channel,
    required this._wrappedDekStore,
    RandomDekGenerator? generateDek,
  }) : _generateDek = generateDek ?? _defaultGenerateDek;

  static const String wrappedDekStoreKey = 'telemux.biometric.wrapped_dek.v1';
  static const int _dekLengthBytes = 32;

  final BiometricKeyChannel _channel;
  final SensitiveValueStore _wrappedDekStore;
  final RandomDekGenerator _generateDek;

  List<int>? _cachedDek;
  Future<List<int>>? _inFlight;
  // Bumped by clearCache so a resolve that was in flight when the app locked
  // loses its right to seed the cache (see _cache). Overflow is unreachable:
  // the counter grows once per app lock.
  int _generation = 0;

  Future<List<int>> obtainDek() {
    final List<int>? cached = _cachedDek;
    if (cached != null) {
      return Future<List<int>>.value(cached);
    }
    final Future<List<int>>? pending = _inFlight;
    if (pending != null) {
      return pending;
    }
    final Future<List<int>> request = _resolveDek();
    _inFlight = request;
    _clearInFlightWhenSettled(request);
    return request;
  }

  // Drops the in-flight slot as well: a caller arriving after the lock must
  // not latch onto a pre-lock future and receive a DEK without a fresh
  // prompt. The old resolve's _releaseInFlight stays harmless — its
  // identical() guard no-ops once the slot is null or holds a newer request.
  void clearCache() {
    _cachedDek = null;
    _inFlight = null;
    _generation++;
  }

  // Clears the single-flight slot once the resolve settles. The failure branch
  // swallows the error on this bookkeeping listener (callers of obtainDek hold
  // their own reference to the same future and handle it), so a cancelled
  // prompt never surfaces as an unhandled async error.
  void _clearInFlightWhenSettled(Future<List<int>> request) {
    request.then<void>(
      (List<int> _) => _releaseInFlight(request),
      onError: (Object _) => _releaseInFlight(request),
    );
  }

  void _releaseInFlight(Future<List<int>> request) {
    if (identical(_inFlight, request)) {
      _inFlight = null;
    }
  }

  // Reports whether the persisted DEK can still be unwrapped, without ever
  // triggering a biometric prompt. Reads the stored blob first: with nothing
  // stored there is no secret to lose, so the KEK is never probed. Otherwise the
  // native probe answers valid/invalidated/missing/unavailable synchronously.
  Future<DekInvalidationProbe> probeInvalidation() async {
    final String? storedBlob = await _wrappedDekStore.read(wrappedDekStoreKey);
    if (storedBlob == null) {
      return DekInvalidationProbe.noStoredData;
    }
    return switch (await _channel.probe()) {
      BiometricKeyProbe.valid => DekInvalidationProbe.valid,
      BiometricKeyProbe.invalidated => DekInvalidationProbe.invalidated,
      BiometricKeyProbe.missing => DekInvalidationProbe.missing,
      BiometricKeyProbe.unavailable => DekInvalidationProbe.unavailable,
    };
  }

  // Explicit, irreversible teardown of the credential key material: discards the
  // wrapped DEK blob and deletes the KEK, then clears the cache. Callers use this
  // after an invalidation is detected; the secrets sealed under the old DEK are
  // gone and must be re-entered.
  Future<void> reset() async {
    await _discardPersistedState();
    clearCache();
  }

  // Deletes the blob BEFORE the KEK. A blob without a KEK is a permanent
  // lockout; a KEK without a blob just regenerates a fresh DEK on the next
  // obtain (the no-blob branch of _resolveDek).
  Future<void> _discardPersistedState() async {
    await _wrappedDekStore.delete(wrappedDekStoreKey);
    await _channel.deleteKey();
  }

  Future<List<int>> _resolveDek() async {
    // Captured once, before the first await, and never re-read: re-reading
    // after the awaits would swallow a real clearCache that happened meanwhile
    // and let a post-lock cache seed through the back door.
    final int generation = _generation;
    final String? storedBlob = await _wrappedDekStore.read(wrappedDekStoreKey);
    if (storedBlob != null) {
      // No self-heal: an `invalidated`/`missing` unwrap now propagates as a
      // BiometricKeyException rather than silently re-keying. Detecting the
      // invalidation and wiping the dead secrets is the explicit
      // responsibility of the credential-invalidation flow, so a masked
      // regeneration here would hide the very event the user must be told about.
      final Uint8List wrapped = base64.decode(storedBlob);
      final Uint8List unwrapped = await _channel.unwrap(wrapped);
      return _cache(unwrapped, generation);
    }
    return _generateAndPersistDek(generation);
  }

  Future<List<int>> _generateAndPersistDek(int generation) async {
    final List<int> freshDek = _generateDek();
    final Uint8List wrapped = await _channel.wrap(
      Uint8List.fromList(freshDek),
    );
    await _wrappedDekStore.write(wrappedDekStoreKey, base64.encode(wrapped));
    return _cache(freshDek, generation);
  }

  // Always returns the DEK but seeds the cache only for the current
  // generation. A resolve that was in flight when clearCache ran (app lock)
  // passed the fingerprint prompt before the lock, so its caller keeps the
  // result — dropping it would lose whatever the user just typed and adds no
  // security (that caller holds the DEK either way). What must not happen is
  // this DEK reaching the NEXT caller after unlock without a fresh prompt;
  // the cache is the only channel for that transfer, and the generation
  // check closes exactly that channel.
  List<int> _cache(List<int> dek, int generation) {
    final List<int> stored = List<int>.unmodifiable(dek);
    if (generation == _generation) {
      _cachedDek = stored;
    }
    return stored;
  }

  static List<int> _defaultGenerateDek() {
    final Random random = Random.secure();
    final Uint8List bytes = Uint8List(_dekLengthBytes);
    for (int index = 0; index < _dekLengthBytes; index++) {
      bytes[index] = random.nextInt(256);
    }
    return bytes;
  }
}
