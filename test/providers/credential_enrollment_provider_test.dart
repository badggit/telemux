import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/credential_enrollment_provider.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';

void main() {
  group('CredentialEnrollmentService', () {
    test('writes non-empty passwords to SensitiveValueStore', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final String expectedReference = _expectedReference();
      final ProviderContainer container = _container(
        valueStore: valueStore,
      );
      addTearDown(container.dispose);

      final String credentialReference = await container
          .read(credentialEnrollmentProvider)
          .enrollPassword('swordfish');

      expect(credentialReference, expectedReference);
      expect(valueStore.values, <String, String>{
        expectedReference: 'swordfish',
      });
    });

    test('rejects blank passwords without writing secrets', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final ProviderContainer container = _container(
        valueStore: valueStore,
      );
      addTearDown(container.dispose);

      await expectLater(
        container.read(credentialEnrollmentProvider).enrollPassword('  '),
        throwsA(
          isA<CredentialEnrollmentException>().having(
            (CredentialEnrollmentException error) => error.kind,
            'kind',
            CredentialEnrollmentFailureKind.emptyPassword,
          ),
        ),
      );

      expect(valueStore.values, isEmpty);
      expect(valueStore.writeKeys, isEmpty);
    });

    test('keeps failure messages sanitized on write failure', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        writeFailure: StateError('leaked swordfish'),
      );
      final ProviderContainer container = _container(
        valueStore: valueStore,
      );
      addTearDown(container.dispose);
      final String expectedReference = _expectedReference();

      await expectLater(
        container
            .read(credentialEnrollmentProvider)
            .enrollPassword('swordfish'),
        throwsA(
          isA<CredentialEnrollmentException>()
              .having(
                (CredentialEnrollmentException error) => error.kind,
                'kind',
                CredentialEnrollmentFailureKind.writeFailed,
              )
              .having(
                (CredentialEnrollmentException error) => error.toString(),
                'message',
                allOf(
                  isNot(contains('swordfish')),
                  isNot(contains(expectedReference)),
                  isNot(contains('leaked')),
                ),
              ),
        ),
      );
    });

    test('deletes enrolled password references for cleanup', () async {
      final String expectedReference = _expectedReference();
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          expectedReference: 'swordfish',
        },
      );
      final ProviderContainer container = _container(
        valueStore: valueStore,
      );
      addTearDown(container.dispose);

      await container
          .read(credentialEnrollmentProvider)
          .deletePasswordCredential(expectedReference);

      expect(valueStore.values, isEmpty);
      expect(valueStore.deleteKeys, <String>[expectedReference]);
    });

    test('maps delete failures to sanitized typed failures', () async {
      final String expectedReference = _expectedReference();
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          expectedReference: 'swordfish',
        },
        deleteFailure: StateError('leaked $expectedReference swordfish'),
      );
      final ProviderContainer container = _container(
        valueStore: valueStore,
      );
      addTearDown(container.dispose);

      await expectLater(
        container
            .read(credentialEnrollmentProvider)
            .deletePasswordCredential(expectedReference),
        throwsA(
          isA<CredentialEnrollmentException>()
              .having(
                (CredentialEnrollmentException error) => error.kind,
                'kind',
                CredentialEnrollmentFailureKind.deleteFailed,
              )
              .having(
                (CredentialEnrollmentException error) => error.toString(),
                'message',
                allOf(
                  isNot(contains('swordfish')),
                  isNot(contains(expectedReference)),
                  isNot(contains('leaked')),
                ),
              ),
        ),
      );
    });

    test('rejects invalid delete references before storage access', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final ProviderContainer container = _container(
        valueStore: valueStore,
      );
      addTearDown(container.dispose);

      await expectLater(
        container
            .read(credentialEnrollmentProvider)
            .deletePasswordCredential('host.local'),
        throwsA(
          isA<CredentialEnrollmentException>().having(
            (CredentialEnrollmentException error) => error.kind,
            'kind',
            CredentialEnrollmentFailureKind.invalidReference,
          ),
        ),
      );

      expect(valueStore.deleteKeys, isEmpty);
    });
  });

  group('PrivateKeyCredentialEnrollmentService', () {
    test('writes unencrypted private keys without passphrases', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator();
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      final String credentialReference = await service.enrollPrivateKey(
        privateKeyPem: '  PEM-CONTAINER  ',
      );

      expect(credentialReference, _expectedPrivateKeyReference());
      expect(valueStore.values, <String, String>{
        _expectedPrivateKeyReference(): 'PEM-CONTAINER',
      });
      expect(validator.encryptedChecks, <String>['PEM-CONTAINER']);
      expect(validator.parsedPrivateKeyPem, 'PEM-CONTAINER');
      expect(validator.parsedPassphrase, isNull);
    });

    test('writes encrypted private keys with derived passphrase references',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator(encrypted: true);
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      final String credentialReference = await service.enrollPrivateKey(
        privateKeyPem: ' PEM-CONTAINER ',
        passphrase: '  pass phrase  ',
      );

      expect(credentialReference, _expectedPrivateKeyReference());
      expect(valueStore.values, <String, String>{
        _expectedPrivateKeyReference(): 'PEM-CONTAINER',
        _expectedPrivateKeyPassphraseReference(): '  pass phrase  ',
      });
      expect(validator.parsedPassphrase, '  pass phrase  ');
    });

    test('treats empty passphrase strings as absent', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator();
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      await service.enrollPrivateKey(
        privateKeyPem: 'PEM-CONTAINER',
        passphrase: '',
      );

      expect(valueStore.values, <String, String>{
        _expectedPrivateKeyReference(): 'PEM-CONTAINER',
      });
      expect(validator.parsedPassphrase, isNull);
    });

    test('rejects blank PEM before writing secrets', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator();
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      final PrivateKeyCredentialEnrollmentException error =
          await _capturePrivateKeyFailure(
        service.enrollPrivateKey(privateKeyPem: '  '),
      );

      expect(
        error.kind,
        PrivateKeyCredentialEnrollmentFailureKind.emptyPrivateKey,
      );
      expect(valueStore.writeKeys, isEmpty);
      expect(validator.encryptedChecks, isEmpty);
    });

    test('requires passphrases for encrypted private keys', () async {
      for (final String? passphrase in <String?>[null, '']) {
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
        final _RecordingPrivateKeyValidator validator =
            _RecordingPrivateKeyValidator(encrypted: true);
        final PrivateKeyCredentialEnrollmentService service =
            _privateKeyService(
          valueStore: valueStore,
          validator: validator,
        );

        final PrivateKeyCredentialEnrollmentException error =
            await _capturePrivateKeyFailure(
          service.enrollPrivateKey(
            privateKeyPem: 'PEM-CONTAINER',
            passphrase: passphrase,
          ),
        );

        expect(
          error.kind,
          PrivateKeyCredentialEnrollmentFailureKind.missingPassphrase,
        );
        expect(valueStore.writeKeys, isEmpty);
        expect(validator.parseCount, 0);
      }
    });

    test('rejects unnecessary passphrases for unencrypted private keys',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator();
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      final PrivateKeyCredentialEnrollmentException error =
          await _capturePrivateKeyFailure(
        service.enrollPrivateKey(
          privateKeyPem: 'PEM-CONTAINER',
          passphrase: ' ',
        ),
      );

      expect(
        error.kind,
        PrivateKeyCredentialEnrollmentFailureKind.unnecessaryPassphrase,
      );
      expect(valueStore.writeKeys, isEmpty);
      expect(validator.parseCount, 0);
    });

    test('maps parser failures and empty parser results to invalidPrivateKey',
        () async {
      for (final _RecordingPrivateKeyValidator validator
          in <_RecordingPrivateKeyValidator>[
        _RecordingPrivateKeyValidator(encryptedFailure: true),
        _RecordingPrivateKeyValidator(parserFailure: true),
        _RecordingPrivateKeyValidator(keyPairCount: 0),
      ]) {
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
        final PrivateKeyCredentialEnrollmentService service =
            _privateKeyService(
          valueStore: valueStore,
          validator: validator,
        );

        final PrivateKeyCredentialEnrollmentException error =
            await _capturePrivateKeyFailure(
          service.enrollPrivateKey(privateKeyPem: 'PEM-CONTAINER'),
        );

        expect(
          error.kind,
          PrivateKeyCredentialEnrollmentFailureKind.invalidPrivateKey,
        );
        expect(valueStore.writeKeys, isEmpty);
        _expectPrivateKeyFailureIsSanitized(error);
      }
    });

    test('maps reference generation failures to sanitized typed failures',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator();
      final PrivateKeyCredentialEnrollmentService service =
          PrivateKeyCredentialEnrollmentService(
        valueStore: valueStore,
        referenceGenerator: CredentialReferenceGenerator(
          byteLength: 8,
          entropySource: _fixedEntropy,
        ),
        encryptedDetector: validator.isEncrypted,
        privateKeyParser: validator.parse,
      );

      final PrivateKeyCredentialEnrollmentException error =
          await _capturePrivateKeyFailure(
        service.enrollPrivateKey(privateKeyPem: 'PEM-CONTAINER'),
      );

      expect(
        error.kind,
        PrivateKeyCredentialEnrollmentFailureKind.referenceGenerationFailed,
      );
      expect(valueStore.writeKeys, isEmpty);
      _expectPrivateKeyFailureIsSanitized(error);
    });

    test('maps private-key write failures to sanitized typed failures',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        writeFailure: StateError('leaked PEM-CONTAINER pass phrase'),
      );
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator();
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      final PrivateKeyCredentialEnrollmentException error =
          await _capturePrivateKeyFailure(
        service.enrollPrivateKey(privateKeyPem: 'PEM-CONTAINER'),
      );

      expect(error.kind, PrivateKeyCredentialEnrollmentFailureKind.writeFailed);
      _expectPrivateKeyFailureIsSanitized(error);
    });

    test('rolls back private-key writes when passphrase writes fail', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        failingWriteKeys: <String>{_expectedPrivateKeyPassphraseReference()},
      );
      final _RecordingPrivateKeyValidator validator =
          _RecordingPrivateKeyValidator(encrypted: true);
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
        validator: validator,
      );

      final PrivateKeyCredentialEnrollmentException error =
          await _capturePrivateKeyFailure(
        service.enrollPrivateKey(
          privateKeyPem: 'PEM-CONTAINER',
          passphrase: 'pass phrase',
        ),
      );

      expect(error.kind, PrivateKeyCredentialEnrollmentFailureKind.writeFailed);
      expect(valueStore.values, isEmpty);
      expect(valueStore.writeKeys, <String>[
        _expectedPrivateKeyReference(),
        _expectedPrivateKeyPassphraseReference(),
      ]);
      expect(valueStore.deleteKeys, <String>[_expectedPrivateKeyReference()]);
      _expectPrivateKeyFailureIsSanitized(error);
    });

    test('deletes private-key and derived passphrase references', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          _expectedPrivateKeyReference(): 'PEM-CONTAINER',
          _expectedPrivateKeyPassphraseReference(): 'pass phrase',
          'unrelated': 'kept',
        },
      );
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
      );

      await service.deletePrivateKeyCredential(_expectedPrivateKeyReference());

      expect(valueStore.values, <String, String>{'unrelated': 'kept'});
      expect(valueStore.deleteKeys, <String>[
        _expectedPrivateKeyReference(),
        _expectedPrivateKeyPassphraseReference(),
      ]);
    });

    test('rejects invalid private-key delete references before storage access',
        () async {
      for (final String reference in <String>[
        'host.local',
        _expectedReference(),
        '$telemuxPrivateKeyCredentialReferencePrefix.',
      ]) {
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
        final PrivateKeyCredentialEnrollmentService service =
            _privateKeyService(
          valueStore: valueStore,
        );

        final PrivateKeyCredentialEnrollmentException error =
            await _capturePrivateKeyFailure(
          service.deletePrivateKeyCredential(reference),
        );

        expect(
          error.kind,
          PrivateKeyCredentialEnrollmentFailureKind.invalidReference,
        );
        expect(valueStore.deleteKeys, isEmpty);
      }
    });

    test('maps private-key delete failures to sanitized typed failures',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          _expectedPrivateKeyReference(): 'PEM-CONTAINER',
          _expectedPrivateKeyPassphraseReference(): 'pass phrase',
        },
        deleteFailure: StateError('leaked PEM-CONTAINER pass phrase'),
      );
      final PrivateKeyCredentialEnrollmentService service = _privateKeyService(
        valueStore: valueStore,
      );

      final PrivateKeyCredentialEnrollmentException error =
          await _capturePrivateKeyFailure(
        service.deletePrivateKeyCredential(_expectedPrivateKeyReference()),
      );

      expect(
          error.kind, PrivateKeyCredentialEnrollmentFailureKind.deleteFailed);
      expect(valueStore.deleteKeys, <String>[
        _expectedPrivateKeyReference(),
        _expectedPrivateKeyPassphraseReference(),
      ]);
      _expectPrivateKeyFailureIsSanitized(error);
    });
  });
}

ProviderContainer _container({
  required _FakeSensitiveValueStore valueStore,
}) {
  return ProviderContainer(
    overrides: [
      credentialEnrollmentValueStoreProvider.overrideWith((Ref ref) {
        return valueStore;
      }),
      credentialReferenceGeneratorProvider.overrideWith((Ref ref) {
        return CredentialReferenceGenerator(
          entropySource: (int byteLength) {
            return List<int>.filled(byteLength, 7, growable: false);
          },
          byteLength: 18,
        );
      }),
    ],
  );
}

String _expectedReference() {
  return '$telemuxPasswordCredentialReferencePrefix.${_expectedToken()}';
}

String _expectedPrivateKeyReference() {
  return '$telemuxPrivateKeyCredentialReferencePrefix.${_expectedToken()}';
}

String _expectedPrivateKeyPassphraseReference() {
  return '$telemuxPrivateKeyPassphraseCredentialReferencePrefix.${_expectedToken()}';
}

String _expectedToken() {
  final String token = base64Url
      .encode(List<int>.filled(18, 7, growable: false))
      .replaceAll('=', '');

  return token;
}

List<int> _fixedEntropy(int byteLength) {
  return List<int>.filled(byteLength, 7, growable: false);
}

PrivateKeyCredentialEnrollmentService _privateKeyService({
  required _FakeSensitiveValueStore valueStore,
  _RecordingPrivateKeyValidator? validator,
}) {
  final _RecordingPrivateKeyValidator effectiveValidator =
      validator ?? _RecordingPrivateKeyValidator();

  return PrivateKeyCredentialEnrollmentService(
    valueStore: valueStore,
    referenceGenerator: CredentialReferenceGenerator(
      entropySource: _fixedEntropy,
      byteLength: 18,
    ),
    encryptedDetector: effectiveValidator.isEncrypted,
    privateKeyParser: effectiveValidator.parse,
  );
}

Future<PrivateKeyCredentialEnrollmentException> _capturePrivateKeyFailure<T>(
  Future<T> future,
) async {
  try {
    await future;
  } on PrivateKeyCredentialEnrollmentException catch (error) {
    return error;
  }

  fail('Expected PrivateKeyCredentialEnrollmentException');
}

void _expectPrivateKeyFailureIsSanitized(
  PrivateKeyCredentialEnrollmentException error,
) {
  final String message = error.toString();
  expect(message, isNot(contains('PEM-CONTAINER')));
  expect(message, isNot(contains('pass phrase')));
  expect(message, isNot(contains(_expectedPrivateKeyReference())));
  expect(message, isNot(contains(_expectedPrivateKeyPassphraseReference())));
  expect(message, isNot(contains('leaked')));
}

final class _FakeSensitiveValueStore implements SensitiveValueStore {
  _FakeSensitiveValueStore({
    Map<String, String> values = const <String, String>{},
    this.writeFailure,
    this.deleteFailure,
    Set<String> failingWriteKeys = const <String>{},
  })  : values = Map<String, String>.of(values),
        failingWriteKeys = Set<String>.of(failingWriteKeys);

  final Map<String, String> values;
  final Object? writeFailure;
  final Object? deleteFailure;
  final Set<String> failingWriteKeys;
  final List<String> writeKeys = <String>[];
  final List<String> deleteKeys = <String>[];

  @override
  Future<String?> read(String key) {
    throw UnimplementedError();
  }

  @override
  Future<void> write(String key, String value) async {
    writeKeys.add(key);
    final Object? failure = writeFailure;
    if (failure != null) {
      throw failure;
    }
    if (failingWriteKeys.contains(key)) {
      throw StateError('leaked $key');
    }

    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deleteKeys.add(key);
    final Object? failure = deleteFailure;
    if (failure != null) {
      throw failure;
    }

    values.remove(key);
  }
}

final class _RecordingPrivateKeyValidator {
  _RecordingPrivateKeyValidator({
    this.encrypted = false,
    this.encryptedFailure = false,
    this.parserFailure = false,
    this.keyPairCount = 1,
  });

  final bool encrypted;
  final bool encryptedFailure;
  final bool parserFailure;
  final int keyPairCount;
  final List<String> encryptedChecks = <String>[];
  String? parsedPrivateKeyPem;
  String? parsedPassphrase;
  int parseCount = 0;

  bool isEncrypted(String privateKeyPem) {
    encryptedChecks.add(privateKeyPem);
    if (encryptedFailure) {
      throw StateError('leaked $privateKeyPem');
    }

    return encrypted;
  }

  int parse(String privateKeyPem, String? passphrase) {
    parseCount += 1;
    parsedPrivateKeyPem = privateKeyPem;
    parsedPassphrase = passphrase;
    if (parserFailure) {
      throw StateError('leaked $privateKeyPem $passphrase');
    }

    return keyPairCount;
  }
}
