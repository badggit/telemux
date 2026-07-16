import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/biometric_bound_sensitive_value_store.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/secret_envelope_codec.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';

void main() {
  List<int> generateFixedDek() => List<int>.filled(32, 3);

  BiometricDekManager managerFor(_FakeBiometricKeyChannel channel) {
    return BiometricDekManager(
      channel: channel,
      wrappedDekStore: _InMemoryStore(),
      generateDek: generateFixedDek,
    );
  }

  group('BiometricBoundSensitiveValueStore', () {
    test('write stores an envelope and read returns the original value',
        () async {
      final _InMemoryStore inner = _InMemoryStore();
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(_FakeBiometricKeyChannel()),
        codec: codec,
      );

      await store.write('ssh.password.c1', 'top-secret');
      final String stored = inner.values['ssh.password.c1']!;

      expect(codec.isEnvelope(stored), isTrue);
      expect(stored, isNot('top-secret'));
      expect(await store.read('ssh.password.c1'), 'top-secret');
    });

    test('read rejects an envelope copied into another slot as tampered',
        () async {
      final _InMemoryStore inner = _InMemoryStore();
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(_FakeBiometricKeyChannel()),
      );

      await store.write('ssh.password.c1', 'prod-root-password');
      // Simulate the slot-swap attack: re-file the blob under another key.
      inner.values['ssh.password.c2'] = inner.values['ssh.password.c1']!;

      await expectLater(
        store.read('ssh.password.c2'),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.tampered,
          ),
        ),
      );
      expect(await store.read('ssh.password.c1'), 'prod-root-password');
    });

    test('read of a non-envelope value fails closed', () async {
      final _InMemoryStore inner = _InMemoryStore()
        ..values['ssh.key.c1'] = '-----BEGIN OPENSSH PRIVATE KEY-----\nblob\n';
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(_FakeBiometricKeyChannel()),
      );

      await expectLater(
        store.read('ssh.key.c1'),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.malformed,
          ),
        ),
      );
    });

    test('read returns null when the inner store has no value', () async {
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: _InMemoryStore(),
        manager: managerFor(_FakeBiometricKeyChannel()),
      );

      expect(await store.read('missing'), isNull);
    });

    test('write fails closed when biometric is unavailable', () async {
      final _InMemoryStore inner = _InMemoryStore();
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(
          _FakeBiometricKeyChannel(
            wrapError: BiometricKeyFailureKind.unavailable,
          ),
        ),
      );

      await expectLater(
        store.write('ssh.password.c1', 'top-secret'),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.unavailable,
          ),
        ),
      );
      // No plaintext must leak into the inner store on a fail-closed write.
      expect(inner.values, isEmpty);
    });

    test('delete passes through to the inner store', () async {
      final _InMemoryStore inner = _InMemoryStore()
        ..values['ssh.password.c1'] = 'value';
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(_FakeBiometricKeyChannel()),
      );

      await store.delete('ssh.password.c1');

      expect(inner.values.containsKey('ssh.password.c1'), isFalse);
    });

    test(
        'read of a retired tmxk1 blob deletes it and throws supersededScheme '
        'without prompting', () async {
      final _InMemoryStore inner = _InMemoryStore()
        ..values['ssh.password.c1'] =
            'tmxk1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel();
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(channel),
      );

      await expectLater(
        store.read('ssh.password.c1'),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.supersededScheme,
          ),
        ),
      );
      // The retired blob is live ciphertext of a real secret we refuse to
      // open; leaving it stored would contradict the declared retirement.
      expect(inner.values.containsKey('ssh.password.c1'), isFalse);
      // Discarding a retired blob must not cost the user a fingerprint.
      expect(channel.wrapCalls, 0);
      expect(channel.unwrapCalls, 0);
    });

    test('second read of a discarded retired slot returns null', () async {
      final _InMemoryStore inner = _InMemoryStore()
        ..values['ssh.password.c1'] =
            'tmxk1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(_FakeBiometricKeyChannel()),
      );

      await expectLater(
        store.read('ssh.password.c1'),
        throwsA(isA<SecretEnvelopeException>()),
      );

      expect(await store.read('ssh.password.c1'), isNull);
    });

    test('read fails closed when obtaining the DEK is canceled', () async {
      final _InMemoryStore inner = _InMemoryStore()
        ..values['ssh.password.c1'] = 'tmxk2:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(
          _FakeBiometricKeyChannel(
            wrapError: BiometricKeyFailureKind.canceled,
            unwrapError: BiometricKeyFailureKind.canceled,
          ),
        ),
      );

      await expectLater(
        store.read('ssh.password.c1'),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.canceled,
          ),
        ),
      );
    });

    test('write fails closed when obtaining the DEK is canceled', () async {
      final _InMemoryStore inner = _InMemoryStore();
      final BiometricBoundSensitiveValueStore store =
          BiometricBoundSensitiveValueStore(
        inner: inner,
        manager: managerFor(
          _FakeBiometricKeyChannel(
            wrapError: BiometricKeyFailureKind.canceled,
          ),
        ),
      );

      await expectLater(
        store.write('ssh.password.c1', 'top-secret'),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            BiometricKeyFailureKind.canceled,
          ),
        ),
      );
      // Nothing must leak into the inner store on a fail-closed write.
      expect(inner.values, isEmpty);
    });
  });
}

final class _FakeBiometricKeyChannel implements BiometricKeyChannel {
  _FakeBiometricKeyChannel({
    this.wrapError,
    this.unwrapError,
  });

  static const List<int> marker = <int>[0xAA, 0xBB];

  final BiometricKeyFailureKind? wrapError;
  final BiometricKeyFailureKind? unwrapError;

  int wrapCalls = 0;
  int unwrapCalls = 0;

  @override
  Future<BiometricKeyAvailability> status() async =>
      BiometricKeyAvailability.available;

  @override
  Future<BiometricKeyProbe> probe() async => BiometricKeyProbe.valid;

  @override
  Future<Uint8List> wrap(Uint8List data) async {
    wrapCalls++;
    final BiometricKeyFailureKind? error = wrapError;
    if (error != null) {
      throw BiometricKeyException(kind: error);
    }
    return Uint8List.fromList(<int>[...marker, ...data]);
  }

  @override
  Future<Uint8List> unwrap(Uint8List blob) async {
    unwrapCalls++;
    final BiometricKeyFailureKind? error = unwrapError;
    if (error != null) {
      throw BiometricKeyException(kind: error);
    }
    return Uint8List.fromList(blob.sublist(marker.length));
  }

  @override
  Future<void> deleteKey() async {}
}

final class _InMemoryStore implements SensitiveValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
