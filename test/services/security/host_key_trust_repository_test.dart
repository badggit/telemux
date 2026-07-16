import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/host_key_trust_codec.dart';
import 'package:telemux/services/security/host_key_trust_repository.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';

void main() {
  group('PersistedHostKeyTrustRepository', () {
    test('loads an empty store when secure storage has no document', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage();
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustStore store = await repository.load();

      expect(store.pins, isEmpty);
      expect(storage.readCount, 1);
    });

    test('loads persisted pins into a HostKeyTrustStore', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: const JsonHostKeyTrustCodec().encodePins(
          <HostKeyPin>[
            HostKeyPin.normalized(
              host: 'HOST.local',
              port: 22,
              keyType: 'SSH-ED25519',
              fingerprint: 'SHA256:first',
            ),
          ],
        ),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustStore store = await repository.load();

      expect(
        store.check(
          host: 'host.LOCAL',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );
    });

    test('saves current host key pins through the codec', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage();
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        );

      await repository.save(store);

      expect(storage.writeCount, 1);
      final List<HostKeyPin> decoded =
          const JsonHostKeyTrustCodec().decodePins(storage.document ?? '');
      expect(decoded.single.host, 'host.local');
      expect(decoded.single.fingerprint, 'SHA256:first');
    });

    test('clears persisted host key pins', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(document: '{"version":1,"pins":[]}');
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      await repository.clear();

      expect(storage.deleteCount, 1);
      expect(storage.document, isNull);
    });

    test('restores conflicting duplicate persisted pins, earlier record wins',
        () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: _conflictingDocument(
          firstFingerprint: 'SHA256:first',
          secondFingerprint: 'SHA256:second',
        ),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustStore store = await repository.load();

      expect(store.pins.length, 1);
      expect(store.pins.single.host, 'host.local');
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:second',
        ),
        HostKeyTrustDecision.rejected,
      );
    });

    test('restores the mirrored conflicting document deterministically',
        () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: _conflictingDocument(
          firstFingerprint: 'SHA256:second',
          secondFingerprint: 'SHA256:first',
        ),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustStore store = await repository.load();

      expect(store.pins.length, 1);
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:second',
        ),
        HostKeyTrustDecision.accepted,
      );
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.rejected,
      );
    });

    test('restores every key type persisted for one host', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: '{"version":1,"pins":['
            '{"host":"host.local","port":22,"keyType":"ssh-ed25519",'
            '"fingerprint":"SHA256:first"},'
            '{"host":"host.local","port":22,"keyType":"ssh-rsa",'
            '"fingerprint":"SHA256:second"}'
            ']}',
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustStore store = await repository.load();

      expect(store.pins.length, 2);
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-rsa',
          fingerprint: 'SHA256:second',
        ),
        HostKeyTrustDecision.accepted,
      );
    });

    test('forgets one host and restores first-use approval for it', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: '{"version":1,"pins":['
            '{"host":"host.local","port":22,"keyType":"ssh-ed25519",'
            '"fingerprint":"SHA256:first"},'
            '{"host":"other.local","port":22,"keyType":"ssh-ed25519",'
            '"fingerprint":"SHA256:other"}'
            ']}',
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      await repository.forgetHost(host: 'HOST.local.', port: 22);

      expect(storage.writeCount, 1);
      final HostKeyTrustStore reloaded = await repository.load();
      expect(
        reloaded.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.needsApproval,
      );
      expect(
        reloaded.check(
          host: 'other.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:other',
        ),
        HostKeyTrustDecision.accepted,
      );
    });

    test('forgets a host without a stored document without writing', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage();
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      await repository.forgetHost(host: 'host.local', port: 22);

      expect(storage.writeCount, 0);
      expect(storage.document, isNull);
    });

    // Forgetting an unpinned host is a no-op, so it must not rewrite the
    // document: the write would change nothing, and a storage fault would turn
    // a harmless no-op into a thrown writeFailed.
    test('forgets a host that is not pinned without writing', () async {
      const String document = '{"version":1,"pins":['
          '{"host":"other.local","port":22,"keyType":"ssh-ed25519",'
          '"fingerprint":"SHA256:other"}'
          ']}';
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(document: document);
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      await repository.forgetHost(host: 'host.local', port: 22);

      expect(storage.writeCount, 0);
      expect(storage.document, document);
    });

    // The port is part of the target, so forgetting a pinned host on another
    // port removes nothing and must stay a no-op too.
    test('forgets a pinned host on another port without writing', () async {
      const String document = '{"version":1,"pins":['
          '{"host":"host.local","port":22,"keyType":"ssh-ed25519",'
          '"fingerprint":"SHA256:first"}'
          ']}';
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(document: document);
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      await repository.forgetHost(host: 'host.local', port: 2222);

      expect(storage.writeCount, 0);
      expect(storage.document, document);
    });

    // A storage fault must stay invisible when nothing was removed: the early
    // return means writeHostKeyPins is never reached, so no writeFailed throws.
    test('forgets an unpinned host without surfacing a write failure',
        () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: '{"version":1,"pins":['
            '{"host":"other.local","port":22,"keyType":"ssh-ed25519",'
            '"fingerprint":"SHA256:other"}'
            ']}',
        writeFailure: StateError('leaked host.local SHA256:first'),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      await repository.forgetHost(host: 'host.local', port: 22);

      expect(storage.writeCount, 0);
    });

    test('sanitizes forget host write failures', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        document: '{"version":1,"pins":['
            '{"host":"host.local","port":22,"keyType":"ssh-ed25519",'
            '"fingerprint":"SHA256:first"}'
            ']}',
        writeFailure: StateError('leaked host.local SHA256:first'),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustRepositoryException error =
          await _captureRepositoryFailure(
        repository.forgetHost(host: 'host.local', port: 22),
      );

      expect(error.kind, HostKeyTrustRepositoryFailureKind.writeFailed);
      _expectSafeException(error);
    });

    test('sanitizes forget host read failures', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        readFailure: StateError('leaked host.local SHA256:first'),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustRepositoryException error =
          await _captureRepositoryFailure(
        repository.forgetHost(host: 'host.local', port: 22),
      );

      expect(error.kind, HostKeyTrustRepositoryFailureKind.readFailed);
      _expectSafeException(error);
    });

    test('still fails closed on an undecodable document', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(document: 'not-json');
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustRepositoryException error =
          await _captureRepositoryFailure(repository.load());

      expect(error.kind, HostKeyTrustRepositoryFailureKind.invalidData);
      _expectSafeException(error);
    });

    test('sanitizes read failures', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        readFailure: StateError('leaked host.local SHA256:first'),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustRepositoryException error =
          await _captureRepositoryFailure(repository.load());

      expect(error.kind, HostKeyTrustRepositoryFailureKind.readFailed);
      _expectSafeException(error);
    });

    test('sanitizes write failures', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        writeFailure: StateError('leaked host.local SHA256:first'),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        );

      final HostKeyTrustRepositoryException error =
          await _captureRepositoryFailure(repository.save(store));

      expect(error.kind, HostKeyTrustRepositoryFailureKind.writeFailed);
      _expectSafeException(error);
    });

    test('sanitizes delete failures', () async {
      final _FakeSecureHostKeyTrustStorage storage =
          _FakeSecureHostKeyTrustStorage(
        deleteFailure: StateError('leaked host.local SHA256:first'),
      );
      final PersistedHostKeyTrustRepository repository =
          _repository(storage: storage);

      final HostKeyTrustRepositoryException error =
          await _captureRepositoryFailure(repository.clear());

      expect(error.kind, HostKeyTrustRepositoryFailureKind.deleteFailed);
      _expectSafeException(error);
    });
  });
}

// Two records that collide on (canonical host, port, keyType) through differing
// spellings, so restore must pick a winner instead of failing the document.
String _conflictingDocument({
  required String firstFingerprint,
  required String secondFingerprint,
}) {
  return '{"version":1,"pins":['
      '{"host":"host.local","port":22,"keyType":"ssh-ed25519",'
      '"fingerprint":"$firstFingerprint"},'
      '{"host":"HOST.local","port":22,"keyType":"SSH-ED25519",'
      '"fingerprint":"$secondFingerprint"}'
      ']}';
}

PersistedHostKeyTrustRepository _repository({
  required SecureHostKeyTrustStorage storage,
}) {
  return PersistedHostKeyTrustRepository(
    storage: storage,
    codec: const JsonHostKeyTrustCodec(),
  );
}

Future<HostKeyTrustRepositoryException> _captureRepositoryFailure(
  Future<void> future,
) async {
  try {
    await future;
  } on HostKeyTrustRepositoryException catch (error) {
    return error;
  }

  fail('Expected HostKeyTrustRepositoryException');
}

void _expectSafeException(HostKeyTrustRepositoryException error) {
  final String message = error.toString();

  expect(message, isNot(contains('host.local')));
  expect(message, isNot(contains('SHA256:first')));
  expect(message, isNot(contains('leaked')));
}

final class _FakeSecureHostKeyTrustStorage
    implements SecureHostKeyTrustStorage {
  _FakeSecureHostKeyTrustStorage({
    this.document,
    this.readFailure,
    this.writeFailure,
    this.deleteFailure,
  });

  String? document;
  final Object? readFailure;
  final Object? writeFailure;
  final Object? deleteFailure;
  int readCount = 0;
  int writeCount = 0;
  int deleteCount = 0;

  @override
  Future<String?> readHostKeyPins() async {
    readCount += 1;

    final Object? failure = readFailure;
    if (failure != null) {
      throw failure;
    }

    return document;
  }

  @override
  Future<void> writeHostKeyPins(String encodedPins) async {
    writeCount += 1;

    final Object? failure = writeFailure;
    if (failure != null) {
      throw failure;
    }

    document = encodedPins;
  }

  @override
  Future<void> deleteHostKeyPins() async {
    deleteCount += 1;

    final Object? failure = deleteFailure;
    if (failure != null) {
      throw failure;
    }

    document = null;
  }
}
