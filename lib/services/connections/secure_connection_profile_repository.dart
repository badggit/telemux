import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_codec.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

const String telemuxConnectionProfilesDocumentKey =
    'telemux.connection_profiles.v1';

enum SecureConnectionProfileRepositoryFailureKind {
  readFailed,
  writeFailed,
  deleteFailed,
  invalidData,
}

final class SecureConnectionProfileRepositoryException implements Exception {
  const SecureConnectionProfileRepositoryException({
    required this.kind,
  });

  final SecureConnectionProfileRepositoryFailureKind kind;

  @override
  String toString() {
    return 'Secure connection profile repository failed: ${kind.name}';
  }
}

final class SecureConnectionProfileRepository
    implements ConnectionProfileRepository {
  const SecureConnectionProfileRepository({
    required SecureStorageClient storage,
    required ConnectionProfileCodec codec,
    ConnectionProfileValidator validator = const ConnectionProfileValidator(),
    required ConnectionProfileIdGenerator idGenerator,
    this.documentKey = telemuxConnectionProfilesDocumentKey,
  })  : _storage = storage,
        _codec = codec,
        _validator = validator,
        _idGenerator = idGenerator;

  final SecureStorageClient _storage;
  final ConnectionProfileCodec _codec;
  final ConnectionProfileValidator _validator;
  final ConnectionProfileIdGenerator _idGenerator;
  final String documentKey;

  @override
  Future<List<ConnectionProfile>> loadProfiles() async {
    return List<ConnectionProfile>.unmodifiable(await _readProfiles());
  }

  @override
  Future<ConnectionProfile> saveDraft(ConnectionProfileDraft draft) async {
    final List<ConnectionProfile> profiles =
        List<ConnectionProfile>.of(await _readProfiles());
    final ConnectionProfile profile = _validator.createProfile(
      id: _idGenerator(),
      draft: draft,
    );
    _validateGeneratedProfile(profile);
    profiles.add(profile);

    await _writeProfiles(profiles);

    return profile;
  }

  @override
  Future<void> deleteProfile(String id) async {
    final List<ConnectionProfile> profiles =
        List<ConnectionProfile>.of(await _readProfiles());
    final int originalLength = profiles.length;
    profiles.removeWhere((ConnectionProfile profile) {
      return profile.id == id;
    });

    if (profiles.length == originalLength) {
      return;
    }

    if (profiles.isEmpty) {
      await _deleteProfilesDocument();
      return;
    }

    await _writeProfiles(profiles);
  }

  Future<List<ConnectionProfile>> _readProfiles() async {
    final String? encodedProfiles;
    try {
      encodedProfiles = await _storage.read(key: documentKey);
    } on Object {
      throw const SecureConnectionProfileRepositoryException(
        kind: SecureConnectionProfileRepositoryFailureKind.readFailed,
      );
    }

    if (encodedProfiles == null) {
      return const <ConnectionProfile>[];
    }

    try {
      return _codec.decodeProfiles(encodedProfiles);
    } on Object {
      throw const SecureConnectionProfileRepositoryException(
        kind: SecureConnectionProfileRepositoryFailureKind.invalidData,
      );
    }
  }

  Future<void> _writeProfiles(List<ConnectionProfile> profiles) async {
    final String encodedProfiles;
    try {
      encodedProfiles = _codec.encodeProfiles(profiles);
    } on Object {
      throw const SecureConnectionProfileRepositoryException(
        kind: SecureConnectionProfileRepositoryFailureKind.invalidData,
      );
    }

    try {
      await _storage.write(key: documentKey, value: encodedProfiles);
    } on Object {
      throw const SecureConnectionProfileRepositoryException(
        kind: SecureConnectionProfileRepositoryFailureKind.writeFailed,
      );
    }
  }

  Future<void> _deleteProfilesDocument() async {
    try {
      await _storage.delete(key: documentKey);
    } on Object {
      throw const SecureConnectionProfileRepositoryException(
        kind: SecureConnectionProfileRepositoryFailureKind.deleteFailed,
      );
    }
  }

  void _validateGeneratedProfile(ConnectionProfile profile) {
    if (profile.id.trim().isEmpty) {
      throw const SecureConnectionProfileRepositoryException(
        kind: SecureConnectionProfileRepositoryFailureKind.invalidData,
      );
    }
  }
}
