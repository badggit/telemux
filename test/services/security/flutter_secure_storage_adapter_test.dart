import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

void main() {
  group('telemuxAndroidSecureStorageOptions', () {
    test('uses explicit non-biometric Android secure storage settings', () {
      final Map<String, String> options =
          telemuxAndroidSecureStorageOptions.toMap();

      expect(options['resetOnError'], 'false');
      expect(options['migrateOnAlgorithmChange'], 'true');
      expect(options['enforceBiometrics'], 'false');
      expect(
        options['keyCipherAlgorithm'],
        KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding.name,
      );
      expect(
        options['storageCipherAlgorithm'],
        StorageCipherAlgorithm.AES_GCM_NoPadding.name,
      );
      expect(options['sharedPreferencesName'], 'telemux_secure_storage');
      expect(options['preferencesKeyPrefix'], 'telemux');
    });
  });

  group('FlutterSecureSensitiveValueStore', () {
    test('forwards read, write, and delete through the storage client',
        () async {
      final _FakeSecureStorageClient client = _FakeSecureStorageClient();
      final FlutterSecureSensitiveValueStore store =
          FlutterSecureSensitiveValueStore(client: client);

      await store.write('ssh.password.connection-1', 'secret');
      final String? value = await store.read('ssh.password.connection-1');
      await store.delete('ssh.password.connection-1');

      expect(value, 'secret');
      expect(client.readKeys, <String>['ssh.password.connection-1']);
      expect(
        client.writeCalls,
        <_WriteCall>[
          const _WriteCall(
            key: 'ssh.password.connection-1',
            value: 'secret',
          ),
        ],
      );
      expect(client.deleteKeys, <String>['ssh.password.connection-1']);
      expect(client.values, isEmpty);
    });
  });

  group('FlutterSecureHostKeyTrustStorage', () {
    test('uses the TeleMux host-key document key by default', () async {
      final _FakeSecureStorageClient client = _FakeSecureStorageClient();
      final FlutterSecureHostKeyTrustStorage storage =
          FlutterSecureHostKeyTrustStorage(client: client);

      await storage.writeHostKeyPins('{"version":1,"pins":[]}');
      final String? document = await storage.readHostKeyPins();
      await storage.deleteHostKeyPins();

      expect(document, '{"version":1,"pins":[]}');
      expect(
        client.writeCalls,
        <_WriteCall>[
          const _WriteCall(
            key: telemuxHostKeyTrustDocumentKey,
            value: '{"version":1,"pins":[]}',
          ),
        ],
      );
      expect(client.readKeys, <String>[telemuxHostKeyTrustDocumentKey]);
      expect(client.deleteKeys, <String>[telemuxHostKeyTrustDocumentKey]);
    });

    test('can use an injected document key for migration tests', () async {
      final _FakeSecureStorageClient client = _FakeSecureStorageClient();
      final FlutterSecureHostKeyTrustStorage storage =
          FlutterSecureHostKeyTrustStorage(
        client: client,
        documentKey: 'test.host_keys',
      );

      await storage.writeHostKeyPins('pins');

      expect(client.values, <String, String>{'test.host_keys': 'pins'});
    });
  });
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  final Map<String, String> values = <String, String>{};
  final List<String> readKeys = <String>[];
  final List<_WriteCall> writeCalls = <_WriteCall>[];
  final List<String> deleteKeys = <String>[];

  @override
  Future<String?> read({required String key}) async {
    readKeys.add(key);

    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String value,
  }) async {
    writeCalls.add(_WriteCall(key: key, value: value));
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    deleteKeys.add(key);
    values.remove(key);
  }
}

final class _WriteCall {
  const _WriteCall({
    required this.key,
    required this.value,
  });

  final String key;
  final String value;

  @override
  bool operator ==(Object other) {
    return other is _WriteCall && other.key == key && other.value == value;
  }

  @override
  int get hashCode {
    return Object.hash(key, value);
  }
}
