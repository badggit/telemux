import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/credential_enrollment_provider.dart';
import 'package:telemux/providers/credential_invalidation_provider.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/services/connections/connection_profile_codec.dart';
import 'package:telemux/services/connections/secure_connection_profile_repository.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';

void main() {
  const String passwordReference = '$telemuxPasswordCredentialReferencePrefix.pw';
  const String privateKeyReference =
      '$telemuxPrivateKeyCredentialReferencePrefix.pk';
  const String passphraseReference =
      '$telemuxPrivateKeyPassphraseCredentialReferencePrefix.pk';

  List<int> generateFixedDek() => List<int>.filled(32, 7);

  ConnectionProfile passwordProfile() {
    return const ConnectionProfile(
      id: 'profile-password',
      displayName: 'Password host',
      host: 'host.a',
      port: 22,
      username: 'user',
      authMethod: ConnectionProfileAuthMethod.password,
      credentialReference: passwordReference,
    );
  }

  ConnectionProfile privateKeyProfile() {
    return const ConnectionProfile(
      id: 'profile-key',
      displayName: 'Key host',
      host: 'host.b',
      port: 22,
      username: 'user',
      authMethod: ConnectionProfileAuthMethod.privateKey,
      credentialReference: privateKeyReference,
    );
  }

  String encodedProfilesDoc(List<ConnectionProfile> profiles) {
    return const JsonConnectionProfileCodec().encodeProfiles(profiles);
  }

  group('credentialInvalidationProvider', () {
    test(
        'an invalidated probe with saved data wipes credentials, profiles, and '
        'the DEK, raises the notice, and leaves host-key pins intact', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        probeResult: BiometricKeyProbe.invalidated,
      );
      final _InMemorySensitiveStore dekStore = _InMemorySensitiveStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[0xAA, ...generateFixedDek()],
        );
      final _InMemorySensitiveStore noticeStore = _InMemorySensitiveStore();
      final _InMemorySensitiveStore credentialStore = _InMemorySensitiveStore()
        ..values[passwordReference] = 'password-envelope'
        ..values[privateKeyReference] = 'private-key-envelope'
        ..values[passphraseReference] = 'passphrase-envelope';
      final _FakeSecureStorageClient profileStorage = _FakeSecureStorageClient()
        ..values[telemuxConnectionProfilesDocumentKey] = encodedProfilesDoc(
          <ConnectionProfile>[passwordProfile(), privateKeyProfile()],
        )
        ..values[telemuxHostKeyTrustDocumentKey] = 'host-key-pins';

      final ProviderContainer container = _container(
        channel: channel,
        dekStore: dekStore,
        noticeStore: noticeStore,
        credentialStore: credentialStore,
        profileStorage: profileStorage,
      );
      addTearDown(container.dispose);

      final CredentialInvalidationState state = await container.read(
        credentialInvalidationProvider.future,
      );

      expect(state.noticeActive, isTrue);
      // Credentials (incl. the derived passphrase) are gone.
      expect(credentialStore.values, isEmpty);
      expect(credentialStore.deletedKeys, <String>[
        passwordReference,
        privateKeyReference,
        passphraseReference,
      ]);
      // Profiles doc removed; the host-key pins survive untouched.
      expect(
        profileStorage.values.containsKey(telemuxConnectionProfilesDocumentKey),
        isFalse,
      );
      expect(
        profileStorage.values[telemuxHostKeyTrustDocumentKey],
        'host-key-pins',
      );
      // The DEK was wiped: blob discarded and the KEK deleted.
      expect(
        dekStore.values.containsKey(BiometricDekManager.wrappedDekStoreKey),
        isFalse,
      );
      expect(channel.deleteKeyCalls, 1);
      // The notice flag is persisted so the banner survives regeneration.
      expect(noticeStore.values[credentialsInvalidatedNoticeStoreKey], '1');
    });

    test('a missing probe also wipes and raises the notice', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        probeResult: BiometricKeyProbe.missing,
      );
      final _InMemorySensitiveStore dekStore = _InMemorySensitiveStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[0xAA, ...generateFixedDek()],
        );
      final _InMemorySensitiveStore noticeStore = _InMemorySensitiveStore();
      final _FakeSecureStorageClient profileStorage = _FakeSecureStorageClient()
        ..values[telemuxConnectionProfilesDocumentKey] = encodedProfilesDoc(
          <ConnectionProfile>[passwordProfile()],
        );

      final ProviderContainer container = _container(
        channel: channel,
        dekStore: dekStore,
        noticeStore: noticeStore,
        credentialStore: _InMemorySensitiveStore()
          ..values[passwordReference] = 'password-envelope',
        profileStorage: profileStorage,
      );
      addTearDown(container.dispose);

      final CredentialInvalidationState state = await container.read(
        credentialInvalidationProvider.future,
      );

      expect(state.noticeActive, isTrue);
      expect(channel.deleteKeyCalls, 1);
      expect(noticeStore.values[credentialsInvalidatedNoticeStoreKey], '1');
    });

    test('a valid probe leaves everything intact and shows no notice',
        () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        probeResult: BiometricKeyProbe.valid,
      );
      final _InMemorySensitiveStore dekStore = _InMemorySensitiveStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[0xAA, ...generateFixedDek()],
        );
      final _InMemorySensitiveStore noticeStore = _InMemorySensitiveStore();
      final _InMemorySensitiveStore credentialStore = _InMemorySensitiveStore()
        ..values[passwordReference] = 'password-envelope';
      final _FakeSecureStorageClient profileStorage = _FakeSecureStorageClient()
        ..values[telemuxConnectionProfilesDocumentKey] = encodedProfilesDoc(
          <ConnectionProfile>[passwordProfile()],
        );

      final ProviderContainer container = _container(
        channel: channel,
        dekStore: dekStore,
        noticeStore: noticeStore,
        credentialStore: credentialStore,
        profileStorage: profileStorage,
      );
      addTearDown(container.dispose);

      final CredentialInvalidationState state = await container.read(
        credentialInvalidationProvider.future,
      );

      expect(state.noticeActive, isFalse);
      expect(channel.probeCalls, 1);
      expect(channel.deleteKeyCalls, 0);
      expect(credentialStore.values, isNotEmpty);
      expect(
        profileStorage.values.containsKey(telemuxConnectionProfilesDocumentKey),
        isTrue,
      );
      expect(noticeStore.values, isEmpty);
    });

    test('an unavailable probe never wipes (fail-safe)', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        probeResult: BiometricKeyProbe.unavailable,
      );
      final _InMemorySensitiveStore dekStore = _InMemorySensitiveStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[0xAA, ...generateFixedDek()],
        );
      final _InMemorySensitiveStore credentialStore = _InMemorySensitiveStore()
        ..values[passwordReference] = 'password-envelope';

      final ProviderContainer container = _container(
        channel: channel,
        dekStore: dekStore,
        noticeStore: _InMemorySensitiveStore(),
        credentialStore: credentialStore,
        profileStorage: _FakeSecureStorageClient()
          ..values[telemuxConnectionProfilesDocumentKey] = encodedProfilesDoc(
            <ConnectionProfile>[passwordProfile()],
          ),
      );
      addTearDown(container.dispose);

      final CredentialInvalidationState state = await container.read(
        credentialInvalidationProvider.future,
      );

      expect(state.noticeActive, isFalse);
      expect(channel.deleteKeyCalls, 0);
      expect(credentialStore.values, isNotEmpty);
    });

    test('an already-set notice flag shows the notice without probing', () async {
      final _FakeBiometricKeyChannel channel = _FakeBiometricKeyChannel(
        probeResult: BiometricKeyProbe.valid,
      );
      final _InMemorySensitiveStore dekStore = _InMemorySensitiveStore()
        ..values[BiometricDekManager.wrappedDekStoreKey] = base64.encode(
          <int>[0xAA, ...generateFixedDek()],
        );
      final _InMemorySensitiveStore noticeStore = _InMemorySensitiveStore()
        ..values[credentialsInvalidatedNoticeStoreKey] = '1';
      final _InMemorySensitiveStore credentialStore = _InMemorySensitiveStore()
        ..values[passwordReference] = 'password-envelope';

      final ProviderContainer container = _container(
        channel: channel,
        dekStore: dekStore,
        noticeStore: noticeStore,
        credentialStore: credentialStore,
        profileStorage: _FakeSecureStorageClient(),
      );
      addTearDown(container.dispose);

      final CredentialInvalidationState state = await container.read(
        credentialInvalidationProvider.future,
      );

      expect(state.noticeActive, isTrue);
      // A persisted notice must not re-probe or re-wipe on every launch.
      expect(channel.probeCalls, 0);
      expect(channel.deleteKeyCalls, 0);
      expect(credentialStore.values, isNotEmpty);
    });

    test('dismiss clears the persisted flag and hides the notice', () async {
      final _InMemorySensitiveStore noticeStore = _InMemorySensitiveStore()
        ..values[credentialsInvalidatedNoticeStoreKey] = '1';

      final ProviderContainer container = _container(
        channel: _FakeBiometricKeyChannel(probeResult: BiometricKeyProbe.valid),
        dekStore: _InMemorySensitiveStore(),
        noticeStore: noticeStore,
        credentialStore: _InMemorySensitiveStore(),
        profileStorage: _FakeSecureStorageClient(),
      );
      addTearDown(container.dispose);

      final CredentialInvalidationState initial = await container.read(
        credentialInvalidationProvider.future,
      );
      expect(initial.noticeActive, isTrue);

      await container
          .read(credentialInvalidationProvider.notifier)
          .dismiss();

      expect(
        noticeStore.values.containsKey(credentialsInvalidatedNoticeStoreKey),
        isFalse,
      );
      expect(
        container.read(credentialInvalidationProvider).value?.noticeActive,
        isFalse,
      );
    });
  });
}

ProviderContainer _container({
  required _FakeBiometricKeyChannel channel,
  required _InMemorySensitiveStore dekStore,
  required _InMemorySensitiveStore noticeStore,
  required _InMemorySensitiveStore credentialStore,
  required _FakeSecureStorageClient profileStorage,
}) {
  return ProviderContainer(
    overrides: [
      biometricDekManagerProvider.overrideWith((Ref ref) {
        return BiometricDekManager(
          channel: channel,
          wrappedDekStore: dekStore,
        );
      }),
      credentialsInvalidatedNoticeStoreProvider.overrideWith((Ref ref) {
        return noticeStore;
      }),
      credentialEnrollmentValueStoreProvider.overrideWith((Ref ref) {
        return credentialStore;
      }),
      connectionProfileStorageClientProvider.overrideWith((Ref ref) {
        return profileStorage;
      }),
    ],
  );
}

final class _InMemorySensitiveStore implements SensitiveValueStore {
  final Map<String, String> values = <String, String>{};
  final List<String> deletedKeys = <String>[];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
    deletedKeys.add(key);
  }
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

final class _FakeBiometricKeyChannel implements BiometricKeyChannel {
  _FakeBiometricKeyChannel({required this.probeResult});

  final BiometricKeyProbe probeResult;
  int probeCalls = 0;
  int deleteKeyCalls = 0;

  @override
  Future<BiometricKeyAvailability> status() async =>
      BiometricKeyAvailability.available;

  @override
  Future<BiometricKeyProbe> probe() async {
    probeCalls++;
    return probeResult;
  }

  @override
  Future<Uint8List> wrap(Uint8List data) async => data;

  @override
  Future<Uint8List> unwrap(Uint8List blob) async => blob;

  @override
  Future<void> deleteKey() async {
    deleteKeyCalls++;
  }
}
