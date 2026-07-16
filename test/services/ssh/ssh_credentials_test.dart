import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/secret_envelope_codec.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';
import 'package:telemux/services/ssh/ssh_connection_lifecycle.dart';
import 'package:telemux/services/ssh/ssh_credentials.dart';

void main() {
  group('SshCredentialProvider', () {
    test('reads the password secret eagerly during resolve', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          'password-1': 'swordfish',
        },
      );
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: valueStore,
      );

      final SshAuthOptions auth = await provider.resolve(
        const SshPasswordCredentialRef(passwordKey: 'password-1'),
      );

      // The secret is materialized during resolve so no biometric prompt can
      // fire later inside the SSH handshake.
      expect(valueStore.readKeys, <String>['password-1']);
      final SshPasswordAuthOptions passwordAuth =
          auth as SshPasswordAuthOptions;
      // The callback replays the already-read value without re-reading storage.
      expect(await passwordAuth.passwordProvider(), 'swordfish');
      expect(valueStore.readKeys, <String>['password-1']);
    });

    test('surfaces sanitized missing secret failures eagerly from resolve',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: valueStore,
      );

      await expectLater(
        provider.resolve(
          const SshPasswordCredentialRef(passwordKey: 'missing-password'),
        ),
        throwsA(
          isA<SshCredentialException>()
              .having(
                (SshCredentialException error) => error.kind,
                'kind',
                SshCredentialFailureKind.missingSecret,
              )
              .having(
                (SshCredentialException error) => error.toString(),
                'message',
                isNot(contains('missing-password')),
              ),
        ),
      );
    });

    test('rejects invalid secret references before storage access', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: valueStore,
      );

      await expectLater(
        provider.resolve(
          const SshPasswordCredentialRef(passwordKey: ' '),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.invalidReference,
          ),
        ),
      );
      expect(valueStore.readKeys, isEmpty);
    });

    test('reads private key and passphrase only for private-key refs',
        () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          'key-1': 'PRIVATE KEY',
          'passphrase-1': 'passphrase',
        },
      );
      final _RecordingKeyPairParser parser = _RecordingKeyPairParser();
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: valueStore,
        keyPairParser: parser.parse,
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(
            privateKeyKey: 'key-1',
            passphraseKey: 'passphrase-1',
          ),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.emptyKeyPairList,
          ),
        ),
      );

      expect(valueStore.readKeys, <String>['key-1', 'passphrase-1']);
      expect(parser.privateKeyPem, 'PRIVATE KEY');
      expect(parser.passphrase, 'passphrase');
    });

    test('sanitizes private-key parser and storage failures', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          'key-1': 'PRIVATE KEY swordfish',
        },
      );
      final SshCredentialProvider parserFailingProvider = SshCredentialProvider(
        valueStore: valueStore,
        keyPairParser: (String privateKeyPem, String? passphrase) {
          throw StateError('parser leaked $privateKeyPem');
        },
      );

      await expectLater(
        parserFailingProvider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.toString(),
            'message',
            isNot(contains('swordfish')),
          ),
        ),
      );

      final SshCredentialProvider readFailingProvider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(failReads: true),
      );
      await expectLater(
        readFailingProvider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.readFailed,
          ),
        ),
      );
    });

    test('maps a biometric unlock failure to unlockRequired', () async {
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(
          readError: const BiometricKeyException(
            kind: BiometricKeyFailureKind.canceled,
          ),
        ),
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.unlockRequired,
          ),
        ),
      );
    });

    test('maps an invalidated biometric key to unlockInvalidated', () async {
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(
          readError: const BiometricKeyException(
            kind: BiometricKeyFailureKind.invalidated,
          ),
        ),
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.unlockInvalidated,
          ),
        ),
      );
    });

    test('maps a missing biometric key to unlockInvalidated', () async {
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(
          readError: const BiometricKeyException(
            kind: BiometricKeyFailureKind.missing,
          ),
        ),
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.unlockInvalidated,
          ),
        ),
      );
    });

    test('maps a key decryption failure to keyMaterialInvalid', () async {
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
        values: <String, String>{
          'key-1': 'ENCRYPTED PRIVATE KEY',
        },
      );
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: valueStore,
        keyPairParser: (String privateKeyPem, String? passphrase) {
          throw SSHKeyDecryptError('Invalid passphrase');
        },
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.keyMaterialInvalid,
          ),
        ),
      );
    });

    test('maps a tampered envelope to unlockInvalidated', () async {
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(
          readError: const SecretEnvelopeException(
            kind: SecretEnvelopeFailureKind.tampered,
          ),
        ),
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.unlockInvalidated,
          ),
        ),
      );
    });

    test('maps a superseded envelope scheme to unlockInvalidated', () async {
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(
          readError: const SecretEnvelopeException(
            kind: SecretEnvelopeFailureKind.supersededScheme,
          ),
        ),
      );

      // A retired envelope scheme means the blob was deliberately discarded;
      // the user's remedy is the same as after a biometric change: re-enter
      // the secret, so it must not degrade into a generic readFailed.
      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.unlockInvalidated,
          ),
        ),
      );
    });

    test('maps a malformed envelope to readFailed', () async {
      final SshCredentialProvider provider = SshCredentialProvider(
        valueStore: _FakeSensitiveValueStore(
          readError: const SecretEnvelopeException(
            kind: SecretEnvelopeFailureKind.malformed,
          ),
        ),
      );

      await expectLater(
        provider.resolve(
          const SshPrivateKeyCredentialRef(privateKeyKey: 'key-1'),
        ),
        throwsA(
          isA<SshCredentialException>().having(
            (SshCredentialException error) => error.kind,
            'kind',
            SshCredentialFailureKind.readFailed,
          ),
        ),
      );
    });
  });
}

final class _RecordingKeyPairParser {
  String? privateKeyPem;
  String? passphrase;

  List<Never> parse(String privateKeyPem, String? passphrase) {
    this.privateKeyPem = privateKeyPem;
    this.passphrase = passphrase;

    return const <Never>[];
  }
}

final class _FakeSensitiveValueStore implements SensitiveValueStore {
  _FakeSensitiveValueStore({
    Map<String, String> values = const <String, String>{},
    this.failReads = false,
    this.readError,
  }) : values = Map<String, String>.of(values);

  final Map<String, String> values;
  final bool failReads;
  final Object? readError;
  final List<String> readKeys = <String>[];

  @override
  Future<String?> read(String key) async {
    readKeys.add(key);
    final Object? error = readError;
    if (error != null) {
      throw error;
    }
    if (failReads) {
      throw StateError('storage leaked swordfish');
    }

    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
