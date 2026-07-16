import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

void main() {
  group('ConnectionProfilesController', () {
    test('persists saved profiles across provider containers', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
      final _IdSequence ids = _IdSequence(<String>['connection-1']);
      final ProviderContainer firstContainer = _container(
        storage: storage,
        idGenerator: ids.next,
      );
      addTearDown(firstContainer.dispose);

      await expectLater(
        firstContainer.read(connectionProfilesProvider.future),
        completion(isEmpty),
      );

      final ConnectionProfileSubmissionResult result = await firstContainer
          .read(connectionProfilesProvider.notifier)
          .saveDraft(
            const ConnectionProfileDraft(
              displayName: '  ',
              host: ' 192.168.1.20 ',
              port: 22,
              username: ' teleuser ',
              authMethod: ConnectionProfileAuthMethod.password,
              credentialReference: ' telemux.ssh.password.v1.ref001 ',
            ),
          );
      expect(result, isA<ConnectionProfileSubmissionSaved>());
      firstContainer.dispose();

      final ProviderContainer secondContainer = _container(storage: storage);
      addTearDown(secondContainer.dispose);

      final List<ConnectionProfile> profiles = await secondContainer.read(
        connectionProfilesProvider.future,
      );

      expect(
        profiles,
        <ConnectionProfile>[
          const ConnectionProfile(
            id: 'connection-1',
            displayName: '192.168.1.20',
            host: '192.168.1.20',
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
            credentialReference: 'telemux.ssh.password.v1.ref001',
          ),
        ],
      );
    });

    test('allows repository provider overrides', () async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(
        <ConnectionProfile>[_profile(id: 'connection-existing')],
      );
      final ProviderContainer container = ProviderContainer(
        overrides: [
          connectionProfileRepositoryProvider.overrideWith((Ref ref) {
            return repository;
          }),
        ],
      );
      addTearDown(container.dispose);

      final List<ConnectionProfile> profiles = await container.read(
        connectionProfilesProvider.future,
      );
      expect(
          profiles, <ConnectionProfile>[_profile(id: 'connection-existing')]);

      await container.read(connectionProfilesProvider.notifier).saveDraft(
            const ConnectionProfileDraft(
              displayName: 'MacBook',
              host: '192.168.1.21',
              port: 22,
              username: 'teleuser',
              authMethod: ConnectionProfileAuthMethod.password,
              credentialReference: 'telemux.ssh.password.v1.ref002',
            ),
          );
      await container
          .read(connectionProfilesProvider.notifier)
          .deleteProfile('connection-existing');

      expect(repository.savedDrafts, hasLength(1));
      expect(repository.deletedIds, <String>['connection-existing']);
    });
  });
}

ProviderContainer _container({
  required _FakeSecureStorageClient storage,
  ConnectionProfileIdGenerator? idGenerator,
}) {
  return ProviderContainer(
    overrides: [
      connectionProfileStorageClientProvider.overrideWith((Ref ref) {
        return storage;
      }),
      if (idGenerator != null)
        connectionProfileIdGeneratorProvider.overrideWith((Ref ref) {
          return idGenerator;
        }),
    ],
  );
}

ConnectionProfile _profile({required String id}) {
  return ConnectionProfile(
    id: id,
    displayName: 'MacBook',
    host: '192.168.1.20',
    port: 22,
    username: 'teleuser',
    authMethod: ConnectionProfileAuthMethod.password,
    credentialReference: 'telemux.ssh.password.v1.ref001',
  );
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({required String key}) async {
    return values[key];
  }

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

final class _FakeConnectionProfileRepository
    implements ConnectionProfileRepository {
  _FakeConnectionProfileRepository(List<ConnectionProfile> profiles)
      : _profiles = List<ConnectionProfile>.of(profiles);

  final List<ConnectionProfile> _profiles;
  final List<ConnectionProfileDraft> savedDrafts = <ConnectionProfileDraft>[];
  final List<String> deletedIds = <String>[];

  @override
  Future<List<ConnectionProfile>> loadProfiles() async {
    return List<ConnectionProfile>.unmodifiable(_profiles);
  }

  @override
  Future<ConnectionProfile> saveDraft(ConnectionProfileDraft draft) async {
    savedDrafts.add(draft);
    final ConnectionProfile profile = ConnectionProfile(
      id: 'connection-new',
      displayName: draft.displayName,
      host: draft.host,
      port: draft.port,
      username: draft.username,
      authMethod: draft.authMethod,
      credentialReference: draft.credentialReference,
    );
    _profiles.add(profile);

    return profile;
  }

  @override
  Future<void> deleteProfile(String id) async {
    deletedIds.add(id);
    _profiles.removeWhere((ConnectionProfile profile) {
      return profile.id == id;
    });
  }
}

final class _IdSequence {
  _IdSequence(List<String> values) : _values = List<String>.of(values);

  final List<String> _values;

  String next() {
    return _values.removeAt(0);
  }
}
