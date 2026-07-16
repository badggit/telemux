import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';

void main() {
  group('InMemoryConnectionProfileRepository', () {
    test('saves valid drafts with generated ids', () async {
      final InMemoryConnectionProfileRepository repository =
          InMemoryConnectionProfileRepository(
        idGenerator: _IdSequence(<String>['profile-1']).next,
      );

      final ConnectionProfile profile = await repository.saveDraft(
        const ConnectionProfileDraft(
          displayName: 'MacBook',
          host: '192.168.1.20',
          port: 22,
          username: 'teleuser',
          authMethod: ConnectionProfileAuthMethod.password,
          credentialReference: 'ssh.password.profile-1',
        ),
      );
      final List<ConnectionProfile> profiles = await repository.loadProfiles();

      expect(profile.id, 'profile-1');
      expect(profile.credentialReference, 'ssh.password.profile-1');
      expect(profiles, <ConnectionProfile>[profile]);
    });

    test('does not save invalid drafts', () async {
      final InMemoryConnectionProfileRepository repository =
          InMemoryConnectionProfileRepository(
        idGenerator: _IdSequence(<String>['profile-1']).next,
      );

      await expectLater(
        repository.saveDraft(
          const ConnectionProfileDraft(
            displayName: 'Invalid',
            host: '',
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
          ),
        ),
        throwsA(isA<ConnectionProfileValidationException>()),
      );

      expect(await repository.loadProfiles(), isEmpty);
    });

    test('returns an immutable profile list', () async {
      final InMemoryConnectionProfileRepository repository =
          InMemoryConnectionProfileRepository(
        idGenerator: _IdSequence(<String>['profile-1']).next,
      );

      await repository.saveDraft(
        const ConnectionProfileDraft(
          displayName: 'Target',
          host: 'host.local',
          port: 22,
          username: 'teleuser',
          authMethod: ConnectionProfileAuthMethod.privateKey,
        ),
      );
      final List<ConnectionProfile> profiles = await repository.loadProfiles();

      expect(
        () => profiles.add(
          const ConnectionProfile(
            id: 'profile-2',
            displayName: 'Other',
            host: '192.168.1.30',
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
          ),
        ),
        throwsUnsupportedError,
      );
    });

    test('deletes profiles by id', () async {
      final InMemoryConnectionProfileRepository repository =
          InMemoryConnectionProfileRepository(
        idGenerator: _IdSequence(<String>['profile-1']).next,
      );

      await repository.saveDraft(
        const ConnectionProfileDraft(
          displayName: 'Target',
          host: 'host.local',
          port: 22,
          username: 'teleuser',
          authMethod: ConnectionProfileAuthMethod.password,
        ),
      );

      await repository.deleteProfile('profile-1');

      expect(await repository.loadProfiles(), isEmpty);
    });
  });
}

final class _IdSequence {
  _IdSequence(this._ids);

  final List<String> _ids;
  int _index = 0;

  String next() {
    final String id = _ids[_index];
    _index += 1;

    return id;
  }
}
