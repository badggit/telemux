import 'host_key_trust_codec.dart';
import 'host_key_trust_store.dart';

abstract interface class SecureHostKeyTrustStorage {
  Future<String?> readHostKeyPins();

  Future<void> writeHostKeyPins(String encodedPins);

  Future<void> deleteHostKeyPins();
}

abstract interface class HostKeyTrustRepository {
  Future<HostKeyTrustStore> load();

  Future<void> save(HostKeyTrustStore store);

  Future<void> clear();

  // Drops every pin for one target. Trust is decided by fingerprint, so a
  // legitimate host key rotation is refused until the old pin is forgotten;
  // this is the only recovery that does not also destroy stored credentials.
  Future<void> forgetHost({required String host, required int port});
}

enum HostKeyTrustRepositoryFailureKind {
  readFailed,
  writeFailed,
  deleteFailed,
  invalidData,
}

final class HostKeyTrustRepositoryException implements Exception {
  const HostKeyTrustRepositoryException({
    required this.kind,
  });

  final HostKeyTrustRepositoryFailureKind kind;

  @override
  String toString() {
    return 'Host key trust repository failed: ${kind.name}';
  }
}

final class PersistedHostKeyTrustRepository implements HostKeyTrustRepository {
  const PersistedHostKeyTrustRepository({
    required SecureHostKeyTrustStorage storage,
    required HostKeyTrustCodec codec,
  })  : _storage = storage,
        _codec = codec;

  final SecureHostKeyTrustStorage _storage;
  final HostKeyTrustCodec _codec;

  @override
  Future<HostKeyTrustStore> load() async {
    final String? encodedPins = await _readEncodedPins();
    if (encodedPins == null) {
      return HostKeyTrustStore();
    }

    return HostKeyTrustStore.restore(_decodePins(encodedPins));
  }

  @override
  Future<void> save(HostKeyTrustStore store) async {
    final String encodedPins;
    try {
      encodedPins = _codec.encodePins(store.pins);
    } on Object {
      throw const HostKeyTrustRepositoryException(
        kind: HostKeyTrustRepositoryFailureKind.invalidData,
      );
    }

    try {
      await _storage.writeHostKeyPins(encodedPins);
    } on Object {
      throw const HostKeyTrustRepositoryException(
        kind: HostKeyTrustRepositoryFailureKind.writeFailed,
      );
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _storage.deleteHostKeyPins();
    } on Object {
      throw const HostKeyTrustRepositoryException(
        kind: HostKeyTrustRepositoryFailureKind.deleteFailed,
      );
    }
  }

  @override
  Future<void> forgetHost({required String host, required int port}) async {
    final String? encodedPins = await _readEncodedPins();
    if (encodedPins == null) {
      return;
    }

    final HostKeyTrustStore store =
        HostKeyTrustStore.restore(_decodePins(encodedPins));
    // Forgetting a host that was never pinned must not touch storage: the
    // rewrite would be a no-op, and a storage fault would turn it into a
    // spurious writeFailed.
    if (!store.removeTarget(host: host, port: port)) {
      return;
    }

    await save(store);
  }

  Future<String?> _readEncodedPins() async {
    try {
      return await _storage.readHostKeyPins();
    } on Object {
      throw const HostKeyTrustRepositoryException(
        kind: HostKeyTrustRepositoryFailureKind.readFailed,
      );
    }
  }

  // A document that cannot be decoded stays fatal on purpose: returning an
  // empty store would silently make every pinned host look new, downgrading
  // trust to first-use. Only record-level conflicts are recoverable, and
  // HostKeyTrustStore.restore absorbs those without throwing.
  List<HostKeyPin> _decodePins(String encodedPins) {
    try {
      return _codec.decodePins(encodedPins);
    } on Object {
      throw const HostKeyTrustRepositoryException(
        kind: HostKeyTrustRepositoryFailureKind.invalidData,
      );
    }
  }
}
