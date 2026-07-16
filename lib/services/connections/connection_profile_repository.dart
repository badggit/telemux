import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';

typedef ConnectionProfileIdGenerator = String Function();

abstract interface class ConnectionProfileRepository {
  Future<List<ConnectionProfile>> loadProfiles();

  Future<ConnectionProfile> saveDraft(ConnectionProfileDraft draft);

  Future<void> deleteProfile(String id);
}

final class IncrementingConnectionProfileIdGenerator {
  int _nextId = 1;

  String call() {
    final String id = 'connection-$_nextId';
    _nextId += 1;

    return id;
  }
}

final class InMemoryConnectionProfileRepository
    implements ConnectionProfileRepository {
  InMemoryConnectionProfileRepository({
    ConnectionProfileValidator validator = const ConnectionProfileValidator(),
    ConnectionProfileIdGenerator? idGenerator,
  })  : _validator = validator,
        _idGenerator =
            idGenerator ?? IncrementingConnectionProfileIdGenerator().call;

  final ConnectionProfileValidator _validator;
  final ConnectionProfileIdGenerator _idGenerator;
  final Map<String, ConnectionProfile> _profiles =
      <String, ConnectionProfile>{};

  @override
  Future<List<ConnectionProfile>> loadProfiles() async {
    return List<ConnectionProfile>.unmodifiable(_profiles.values);
  }

  @override
  Future<ConnectionProfile> saveDraft(ConnectionProfileDraft draft) async {
    final ConnectionProfile profile = _validator.createProfile(
      id: _idGenerator(),
      draft: draft,
    );
    _profiles[profile.id] = profile;

    return profile;
  }

  @override
  Future<void> deleteProfile(String id) async {
    _profiles.remove(id);
  }
}
