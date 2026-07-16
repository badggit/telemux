import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_codec.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';
import 'package:telemux/services/connections/secure_connection_profile_repository.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

void main() {
  group('SecureConnectionProfileRepository', () {
    test('loads an empty immutable list when storage is empty', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      final List<ConnectionProfile> profiles = await repository.loadProfiles();

      expect(profiles, isEmpty);
      expect(storage.readKeys, <String>[telemuxConnectionProfilesDocumentKey]);
      expect(
        () => profiles.add(_profile(id: 'connection-extra')),
        throwsUnsupportedError,
      );
    });

    test('loads persisted profiles and preserves order', () async {
      final List<ConnectionProfile> storedProfiles = <ConnectionProfile>[
        _profile(id: 'connection-1'),
        _profile(id: 'connection-2', host: '10.0.0.5'),
      ];
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        document: _encode(storedProfiles),
      );
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      final List<ConnectionProfile> profiles = await repository.loadProfiles();

      expect(profiles, storedProfiles);
    });

    test(
      'validates and appends generated profiles to the secure document',
      () async {
        final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
          document: _encode(<ConnectionProfile>[
            _profile(id: 'connection-existing'),
          ]),
        );
        final SecureConnectionProfileRepository repository = _repository(
          storage: storage,
          idGenerator: _IdSequence(<String>['connection-new']).next,
        );

        final ConnectionProfile profile = await repository.saveDraft(
          const ConnectionProfileDraft(
            displayName: '  ',
            host: ' 192.168.1.25 ',
            port: 2222,
            username: ' teleuser ',
            authMethod: ConnectionProfileAuthMethod.password,
            credentialReference: ' telemux.ssh.password.v1.ref002 ',
          ),
        );

        expect(
          profile,
          const ConnectionProfile(
            id: 'connection-new',
            displayName: '192.168.1.25',
            host: '192.168.1.25',
            port: 2222,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
            credentialReference: 'telemux.ssh.password.v1.ref002',
          ),
        );
        expect(
          storage.writeKeys,
          <String>[telemuxConnectionProfilesDocumentKey],
        );
        expect(
          const JsonConnectionProfileCodec().decodeProfiles(storage.document!),
          <ConnectionProfile>[
            _profile(id: 'connection-existing'),
            profile,
          ],
        );
      },
    );

    test('does not write invalid drafts', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      await expectLater(
        repository.saveDraft(
          const ConnectionProfileDraft(
            displayName: 'Invalid URI',
            host: 'ssh://example.com',
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
          ),
        ),
        throwsA(isA<ConnectionProfileValidationException>()),
      );

      expect(storage.writeKeys, isEmpty);
      expect(storage.document, isNull);
    });

    test(
      'maps blank generated ids to sanitized invalid data failures',
      () async {
        final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
        final SecureConnectionProfileRepository repository = _repository(
          storage: storage,
          idGenerator: () => ' ',
        );

        final SecureConnectionProfileRepositoryException error =
            await _captureRepositoryFailure(
          repository.saveDraft(
            const ConnectionProfileDraft(
              displayName: 'MacBook',
              host: '192.168.1.20',
              port: 22,
              username: 'teleuser',
              authMethod: ConnectionProfileAuthMethod.password,
            ),
          ),
        );

        expect(
          error.kind,
          SecureConnectionProfileRepositoryFailureKind.invalidData,
        );
        _expectSanitizedRepositoryException(error);
        expect(storage.writeKeys, isEmpty);
      },
    );

    test(
      'deleteProfile writes an updated document when profiles remain',
      () async {
        final ConnectionProfile keptProfile = _profile(
          id: 'connection-2',
          host: '10.0.0.5',
        );
        final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
          document: _encode(<ConnectionProfile>[
            _profile(id: 'connection-1'),
            keptProfile,
          ]),
        );
        final SecureConnectionProfileRepository repository = _repository(
          storage: storage,
        );

        await repository.deleteProfile('connection-1');

        expect(
          storage.writeKeys,
          <String>[telemuxConnectionProfilesDocumentKey],
        );
        expect(storage.deleteKeys, isEmpty);
        expect(
          const JsonConnectionProfileCodec().decodeProfiles(storage.document!),
          <ConnectionProfile>[keptProfile],
        );
      },
    );

    test(
      'deleteProfile deletes the document after removing the last profile',
      () async {
        final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
          document: _encode(<ConnectionProfile>[
            _profile(id: 'connection-1'),
          ]),
        );
        final SecureConnectionProfileRepository repository = _repository(
          storage: storage,
        );

        await repository.deleteProfile('connection-1');

        expect(storage.writeKeys, isEmpty);
        expect(
          storage.deleteKeys,
          <String>[telemuxConnectionProfilesDocumentKey],
        );
        expect(storage.document, isNull);
      },
    );

    test('deleteProfile is a no-op when the id is not present', () async {
      final String encoded = _encode(<ConnectionProfile>[
        _profile(id: 'connection-1'),
      ]);
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        document: encoded,
      );
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      await repository.deleteProfile('missing-profile');

      expect(storage.writeKeys, isEmpty);
      expect(storage.deleteKeys, isEmpty);
      expect(storage.document, encoded);
    });

    test('corrupt stored documents fail closed', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        document: '{"profiles":[{"host":"192.168.1.20"}]}',
      );
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      final SecureConnectionProfileRepositoryException error =
          await _captureRepositoryFailure(repository.loadProfiles());

      expect(
        error.kind,
        SecureConnectionProfileRepositoryFailureKind.invalidData,
      );
      _expectSanitizedRepositoryException(error);
      expect(storage.writeKeys, isEmpty);
      expect(storage.deleteKeys, isEmpty);
    });

    test('maps read failures to sanitized typed failures', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        readFailure: StateError('leaked 192.168.1.20 teleuser secret-ref'),
      );
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      final SecureConnectionProfileRepositoryException error =
          await _captureRepositoryFailure(repository.loadProfiles());

      expect(
        error.kind,
        SecureConnectionProfileRepositoryFailureKind.readFailed,
      );
      _expectSanitizedRepositoryException(error);
    });

    test('maps write failures to sanitized typed failures', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        writeFailure: StateError('leaked 192.168.1.20 teleuser secret-ref'),
      );
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      final SecureConnectionProfileRepositoryException error =
          await _captureRepositoryFailure(
        repository.saveDraft(
          const ConnectionProfileDraft(
            displayName: 'MacBook',
            host: '192.168.1.20',
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
            credentialReference: 'secret-ref',
          ),
        ),
      );

      expect(
        error.kind,
        SecureConnectionProfileRepositoryFailureKind.writeFailed,
      );
      _expectSanitizedRepositoryException(error);
    });

    test('maps delete failures to sanitized typed failures', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        document: _encode(<ConnectionProfile>[
          _profile(id: 'connection-1'),
        ]),
        deleteFailure: StateError('leaked 192.168.1.20 teleuser secret-ref'),
      );
      final SecureConnectionProfileRepository repository = _repository(
        storage: storage,
      );

      final SecureConnectionProfileRepositoryException error =
          await _captureRepositoryFailure(
        repository.deleteProfile('connection-1'),
      );

      expect(
        error.kind,
        SecureConnectionProfileRepositoryFailureKind.deleteFailed,
      );
      _expectSanitizedRepositoryException(error);
    });
  });
}

SecureConnectionProfileRepository _repository({
  required _FakeSecureStorageClient storage,
  ConnectionProfileIdGenerator? idGenerator,
}) {
  return SecureConnectionProfileRepository(
    storage: storage,
    codec: const JsonConnectionProfileCodec(),
    idGenerator: idGenerator ?? _IdSequence(<String>['connection-1']).next,
  );
}

ConnectionProfile _profile({
  required String id,
  String displayName = 'MacBook',
  String host = '192.168.1.20',
  int port = 22,
  String username = 'teleuser',
  ConnectionProfileAuthMethod authMethod = ConnectionProfileAuthMethod.password,
  String? credentialReference = 'telemux.ssh.password.v1.ref001',
}) {
  return ConnectionProfile(
    id: id,
    displayName: displayName,
    host: host,
    port: port,
    username: username,
    authMethod: authMethod,
    credentialReference: credentialReference,
  );
}

String _encode(List<ConnectionProfile> profiles) {
  return const JsonConnectionProfileCodec().encodeProfiles(profiles);
}

Future<SecureConnectionProfileRepositoryException> _captureRepositoryFailure<T>(
  Future<T> future,
) async {
  try {
    await future;
  } on SecureConnectionProfileRepositoryException catch (error) {
    return error;
  }

  fail('Expected SecureConnectionProfileRepositoryException');
}

void _expectSanitizedRepositoryException(
  SecureConnectionProfileRepositoryException error,
) {
  final String message = error.toString();
  expect(message, isNot(contains('MacBook')));
  expect(message, isNot(contains('192.168.1.20')));
  expect(message, isNot(contains('teleuser')));
  expect(message, isNot(contains('secret-ref')));
  expect(message, isNot(contains('profiles')));
  expect(message, isNot(contains(telemuxConnectionProfilesDocumentKey)));
  expect(message, isNot(contains('leaked')));
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  _FakeSecureStorageClient({
    this.document,
    Object? readFailure,
    Object? writeFailure,
    Object? deleteFailure,
  })  : _readFailure = readFailure,
        _writeFailure = writeFailure,
        _deleteFailure = deleteFailure;

  String? document;
  final Object? _readFailure;
  final Object? _writeFailure;
  final Object? _deleteFailure;
  final List<String> readKeys = <String>[];
  final List<String> writeKeys = <String>[];
  final List<String> deleteKeys = <String>[];

  @override
  Future<String?> read({required String key}) async {
    readKeys.add(key);
    final Object? failure = _readFailure;
    if (failure != null) {
      throw failure;
    }

    return document;
  }

  @override
  Future<void> write({required String key, required String value}) async {
    writeKeys.add(key);
    final Object? failure = _writeFailure;
    if (failure != null) {
      throw failure;
    }

    document = value;
  }

  @override
  Future<void> delete({required String key}) async {
    deleteKeys.add(key);
    final Object? failure = _deleteFailure;
    if (failure != null) {
      throw failure;
    }

    document = null;
  }
}

final class _IdSequence {
  _IdSequence(List<String> values) : _values = List<String>.of(values);

  final List<String> _values;

  String next() {
    return _values.removeAt(0);
  }
}
