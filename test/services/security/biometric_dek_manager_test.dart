import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';

void main() {
  final List<int> fixedDek = List<int>.filled(32, 7);
  List<int> generateFixedDek() => fixedDek;

  group('BiometricDekManager', () {
    test('first obtain generates, wraps, and persists the DEK', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel();
      final _InMemoryStore store = _InMemoryStore();
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      final List<int> dek = await manager.obtainDek();

      expect(dek, fixedDek);
      expect(channel.wrapCalls, 1);
      expect(channel.unwrapCalls, 0);
      final String? persisted =
          store.values[BiometricDekManager.wrappedDekStoreKey];
      expect(persisted, isNotNull);
      // Persisted blob is the base64 of the wrapped (marker-prefixed) DEK.
      expect(
        base64.decode(persisted!),
        Uint8List.fromList(<int>[..._FakeBiometricKeyChannel.marker, ...fixedDek]),
      );
    });

    test('second obtain uses the in-memory cache without channel calls',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel();
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      await manager.obtainDek();
      final int wrapAfterFirst = channel.wrapCalls;
      final List<int> second = await manager.obtainDek();

      expect(second, fixedDek);
      expect(channel.wrapCalls, wrapAfterFirst);
      expect(channel.unwrapCalls, 0);
    });

    test('after clearCache obtain unwraps the persisted blob once', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel();
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      await manager.obtainDek();
      manager.clearCache();
      final List<int> reobtained = await manager.obtainDek();

      expect(reobtained, fixedDek);
      expect(channel.wrapCalls, 1);
      expect(channel.unwrapCalls, 1);
    });

    test('concurrent obtains share one prompt (single-flight)', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        gate: Completer<void>(),
      );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      final Future<List<int>> first = manager.obtainDek();
      final Future<List<int>> second = manager.obtainDek();
      channel.gate!.complete();
      final List<List<int>> results = await Future.wait<List<int>>(
        <Future<List<int>>>[first, second],
      );

      expect(results[0], fixedDek);
      expect(results[1], fixedDek);
      expect(channel.wrapCalls, 1);
      expect(channel.unwrapCalls, 0);
    });

    test('single-flight also holds for the unwrap path', () async {
      final _InMemoryStore store = _InMemoryStore();
      final _FakeBiometricKeyChannel seedChannel = _FakeBiometricKeyChannel();
      await BiometricDekManager(
        channel: seedChannel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      ).obtainDek();

      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        gate: Completer<void>(),
      );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      final Future<List<int>> first = manager.obtainDek();
      final Future<List<int>> second = manager.obtainDek();
      channel.gate!.complete();
      await Future.wait<List<int>>(<Future<List<int>>>[first, second]);

      expect(channel.unwrapCalls, 1);
      expect(channel.wrapCalls, 0);
    });

    test('obtain propagates a canceled biometric failure', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        wrapError: BiometricKeyFailureKind.canceled,
      );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      await expectLater(
        manager.obtainDek(),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.canceled,
          ),
        ),
      );
    });

    test('a failed obtain does not cache and can be retried', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        unwrapError: BiometricKeyFailureKind.canceled,
      );
      final _InMemoryStore store = _InMemoryStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...fixedDek],
        );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      await expectLater(
        manager.obtainDek(),
        throwsA(isA<BiometricKeyException>()),
      );
      channel.unwrapError = null;
      final List<int> recovered = await manager.obtainDek();

      expect(recovered, fixedDek);
      expect(channel.unwrapCalls, 2);
    });

    test('an invalidated unwrap propagates instead of self-healing', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        unwrapError: BiometricKeyFailureKind.invalidated,
      );
      // A stale blob wrapping a different (pre-invalidation) DEK is present.
      final _InMemoryStore store = _InMemoryStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...List<int>.filled(32, 9)],
        );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      // The self-heal is gone: an invalidation now surfaces so the explicit
      // wipe+notify flow can react, rather than being masked by a silent re-key.
      await expectLater(
        manager.obtainDek(),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.invalidated,
          ),
        ),
      );

      // Nothing was destroyed or regenerated: no delete, no re-wrap, and the
      // stale blob is left untouched for the wipe flow to handle explicitly.
      expect(channel.unwrapCalls, 1);
      expect(channel.deleteCalls, 0);
      expect(channel.wrapCalls, 0);
      expect(
        store.values[BiometricDekManager.wrappedDekStoreKey],
        base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...List<int>.filled(32, 9)],
        ),
      );
    });

    test('a missing-key unwrap propagates instead of self-healing', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        unwrapError: BiometricKeyFailureKind.missing,
      );
      // A stale blob wrapped under a KEK that no longer exists is present.
      final _InMemoryStore store = _InMemoryStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...List<int>.filled(32, 9)],
        );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      await expectLater(
        manager.obtainDek(),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.missing,
          ),
        ),
      );

      expect(channel.unwrapCalls, 1);
      expect(channel.deleteCalls, 0);
      expect(channel.wrapCalls, 0);
    });

    test('a transient unavailable unwrap propagates and destroys nothing',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        unwrapError: BiometricKeyFailureKind.unavailable,
      );
      final _InMemoryStore store = _InMemoryStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...fixedDek],
        );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      await expectLater(
        manager.obtainDek(),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.unavailable,
          ),
        ),
      );

      // A "not right now" failure must never trigger the heal path: the KEK
      // and the blob both survive so the secrets stay recoverable.
      expect(channel.deleteCalls, 0);
      expect(
        store.values.containsKey(BiometricDekManager.wrappedDekStoreKey),
        isTrue,
      );
    });

    test('clearCache during an in-flight resolve returns the DEK uncached',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        gate: Completer<void>(),
      );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      // The caller passed the fingerprint prompt before the app locked, so
      // the parked resolve must still deliver its DEK to that caller...
      final Future<List<int>> first = manager.obtainDek();
      manager.clearCache();
      channel.gate!.complete();
      expect(await first, fixedDek);

      // ...but the DEK must not seed the cache under the lock: the next
      // obtain has to go back to the channel for a fresh prompt.
      final List<int> second = await manager.obtainDek();
      expect(second, fixedDek);
      expect(channel.wrapCalls, 1);
      expect(channel.unwrapCalls, 1);
    });

    test('clearCache detaches a new obtain from the pre-lock in-flight future',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        gate: Completer<void>(),
      );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      final Future<List<int>> first = manager.obtainDek();
      manager.clearCache();
      // The post-lock caller must not latch onto the pre-lock future and
      // receive a DEK without a fresh prompt: two channel trips, not one.
      final Future<List<int>> second = manager.obtainDek();
      channel.gate!.complete();
      final List<List<int>> results = await Future.wait<List<int>>(
        <Future<List<int>>>[first, second],
      );

      expect(results[0], fixedDek);
      expect(results[1], fixedDek);
      expect(channel.wrapCalls, 2);
    });

    test('probeInvalidation reports noStoredData without probing the KEK',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        probeResult: BiometricKeyProbe.invalidated,
      );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: _InMemoryStore(),
        generateDek: generateFixedDek,
      );

      final DekInvalidationProbe result = await manager.probeInvalidation();

      // With nothing stored there is no secret to lose, so the KEK is never
      // probed and no prompt could ever be raised.
      expect(result, DekInvalidationProbe.noStoredData);
      expect(channel.probeCalls, 0);
    });

    test('probeInvalidation maps each channel probe when a blob is stored',
        () async {
      const Map<BiometricKeyProbe, DekInvalidationProbe> mapping =
          <BiometricKeyProbe, DekInvalidationProbe>{
        BiometricKeyProbe.valid: DekInvalidationProbe.valid,
        BiometricKeyProbe.invalidated: DekInvalidationProbe.invalidated,
        BiometricKeyProbe.missing: DekInvalidationProbe.missing,
        BiometricKeyProbe.unavailable: DekInvalidationProbe.unavailable,
      };

      for (final MapEntry<BiometricKeyProbe, DekInvalidationProbe> entry
          in mapping.entries) {
        final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
          probeResult: entry.key,
        );
        final _InMemoryStore store = _InMemoryStore()
          ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
            <int>[..._FakeBiometricKeyChannel.marker, ...fixedDek],
          );
        final BiometricDekManager manager = BiometricDekManager(
          channel: channel,
          wrappedDekStore: store,
          generateDek: generateFixedDek,
        );

        expect(
          await manager.probeInvalidation(),
          entry.value,
          reason: entry.key.name,
        );
        expect(channel.probeCalls, 1);
        // Probing must never touch the key material: no unwrap, wrap, or delete.
        expect(channel.unwrapCalls, 0);
        expect(channel.wrapCalls, 0);
        expect(channel.deleteCalls, 0);
      }
    });

    test('reset deletes the native key, the wrapped blob, and the cache',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel();
      final _InMemoryStore store = _InMemoryStore();
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      await manager.obtainDek();
      await manager.reset();

      expect(channel.deleteCalls, 1);
      expect(store.values, isEmpty);
      // After reset the next obtain generates and wraps a new DEK again.
      await manager.obtainDek();
      expect(channel.wrapCalls, 2);
    });

    test('a failed blob deletion propagates and leaves the native key intact',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel();
      final _InMemoryStore store = _InMemoryStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...fixedDek],
        )
        ..deleteError = StateError('secure store unavailable');
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      await expectLater(manager.reset(), throwsStateError);

      // Nothing was destroyed: the KEK survives, so the still-present blob
      // remains unwrappable and the state is recoverable.
      expect(channel.deleteCalls, 0);
      expect(
        store.values.containsKey(BiometricDekManager.wrappedDekStoreKey),
        isTrue,
      );
    });

    test('a failed native key deletion still discards the blob first',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        deleteKeyError: BiometricKeyFailureKind.unknown,
      );
      final _InMemoryStore store = _InMemoryStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[..._FakeBiometricKeyChannel.marker, ...fixedDek],
        );
      final BiometricDekManager manager = BiometricDekManager(
        channel: channel,
        wrappedDekStore: store,
        generateDek: generateFixedDek,
      );

      await expectLater(
        manager.reset(),
        throwsA(isA<BiometricKeyException>()),
      );

      // The blob is already gone, so the next obtain takes the "no blob"
      // branch and self-heals by generating a fresh DEK instead of trying to
      // unwrap a stale blob under a half-deleted key.
      expect(store.values, isEmpty);
      channel.deleteKeyError = null;
      final List<int> healed = await manager.obtainDek();
      expect(healed, fixedDek);
      expect(channel.unwrapCalls, 0);
      expect(channel.wrapCalls, 1);
    });
  });
}

final class _FakeBiometricKeyChannel implements BiometricKeyChannel {
  _FakeBiometricKeyChannel({
    this.wrapError,
    this.unwrapError,
    this.deleteKeyError,
    this.probeResult = BiometricKeyProbe.valid,
    this.gate,
  });

  static const List<int> marker = <int>[0xAA, 0xBB];

  BiometricKeyFailureKind? wrapError;
  BiometricKeyFailureKind? unwrapError;
  BiometricKeyFailureKind? deleteKeyError;
  BiometricKeyProbe probeResult;
  Completer<void>? gate;

  int statusCalls = 0;
  int wrapCalls = 0;
  int unwrapCalls = 0;
  int deleteCalls = 0;
  int probeCalls = 0;

  @override
  Future<BiometricKeyAvailability> status() async {
    statusCalls++;
    return BiometricKeyAvailability.available;
  }

  @override
  Future<BiometricKeyProbe> probe() async {
    probeCalls++;
    return probeResult;
  }

  @override
  Future<Uint8List> wrap(Uint8List data) async {
    wrapCalls++;
    await gate?.future;
    final BiometricKeyFailureKind? error = wrapError;
    if (error != null) {
      throw BiometricKeyException(kind: error);
    }
    return Uint8List.fromList(<int>[...marker, ...data]);
  }

  @override
  Future<Uint8List> unwrap(Uint8List blob) async {
    unwrapCalls++;
    await gate?.future;
    final BiometricKeyFailureKind? error = unwrapError;
    if (error != null) {
      throw BiometricKeyException(kind: error);
    }
    return Uint8List.fromList(blob.sublist(marker.length));
  }

  @override
  Future<void> deleteKey() async {
    deleteCalls++;
    final BiometricKeyFailureKind? error = deleteKeyError;
    if (error != null) {
      throw BiometricKeyException(kind: error);
    }
  }
}

final class _InMemoryStore implements SensitiveValueStore {
  final Map<String, String> values = <String, String>{};

  Object? deleteError;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    final Object? error = deleteError;
    if (error != null) {
      throw error;
    }
    values.remove(key);
  }
}
