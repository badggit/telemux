import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'host_key_trust_repository.dart';
import 'sensitive_value_store.dart';

const String telemuxHostKeyTrustDocumentKey = 'telemux.host_key_trust.v1';

const AndroidOptions telemuxAndroidSecureStorageOptions = AndroidOptions(
  resetOnError: false,
  migrateOnAlgorithmChange: true,
  enforceBiometrics: false,
  sharedPreferencesName: 'telemux_secure_storage',
  preferencesKeyPrefix: 'telemux',
);

abstract interface class SecureStorageClient {
  Future<String?> read({required String key});

  Future<void> write({required String key, required String value});

  Future<void> delete({required String key});
}

final class FlutterSecureStorageClient implements SecureStorageClient {
  const FlutterSecureStorageClient({
    FlutterSecureStorage storage = const FlutterSecureStorage(
      aOptions: telemuxAndroidSecureStorageOptions,
    ),
  }) : _storage = storage;

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read({required String key}) {
    return _storage.read(key: key);
  }

  @override
  Future<void> write({
    required String key,
    required String value,
  }) {
    return _storage.write(key: key, value: value);
  }

  @override
  Future<void> delete({required String key}) {
    return _storage.delete(key: key);
  }
}

final class FlutterSecureSensitiveValueStore implements SensitiveValueStore {
  const FlutterSecureSensitiveValueStore({
    SecureStorageClient client = const FlutterSecureStorageClient(),
  }) : _client = client;

  final SecureStorageClient _client;

  @override
  Future<String?> read(String key) {
    return _client.read(key: key);
  }

  @override
  Future<void> write(String key, String value) {
    return _client.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) {
    return _client.delete(key: key);
  }
}

final class FlutterSecureHostKeyTrustStorage
    implements SecureHostKeyTrustStorage {
  const FlutterSecureHostKeyTrustStorage({
    SecureStorageClient client = const FlutterSecureStorageClient(),
    this.documentKey = telemuxHostKeyTrustDocumentKey,
  }) : _client = client;

  final SecureStorageClient _client;
  final String documentKey;

  @override
  Future<String?> readHostKeyPins() {
    return _client.read(key: documentKey);
  }

  @override
  Future<void> writeHostKeyPins(String encodedPins) {
    return _client.write(key: documentKey, value: encodedPins);
  }

  @override
  Future<void> deleteHostKeyPins() {
    return _client.delete(key: documentKey);
  }
}
