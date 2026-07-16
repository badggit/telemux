import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/terminal_resume_descriptor_codec.dart';

const String telemuxTerminalResumeDocumentKey = 'telemux.resume.v1';

abstract interface class TerminalResumeRepository {
  Future<TerminalResumeDescriptor?> load();

  Future<void> save(TerminalResumeDescriptor descriptor);

  Future<void> clear();
}

enum TerminalResumeRepositoryFailureKind {
  readFailed,
  writeFailed,
  deleteFailed,
  invalidData,
}

final class TerminalResumeRepositoryException implements Exception {
  const TerminalResumeRepositoryException({required this.kind});

  final TerminalResumeRepositoryFailureKind kind;

  @override
  String toString() {
    return 'Terminal resume repository failed: ${kind.name}';
  }
}

final class SecureTerminalResumeRepository implements TerminalResumeRepository {
  const SecureTerminalResumeRepository({
    required SecureStorageClient storage,
    required TerminalResumeDescriptorCodec codec,
    String documentKey = telemuxTerminalResumeDocumentKey,
  }) : this._(storage, codec, documentKey);

  const SecureTerminalResumeRepository._(
    this._storage,
    this._codec,
    this.documentKey,
  );

  final SecureStorageClient _storage;
  final TerminalResumeDescriptorCodec _codec;
  final String documentKey;

  @override
  Future<TerminalResumeDescriptor?> load() async {
    final String? encoded = await _readDocument();
    if (encoded == null) {
      return null;
    }

    try {
      return _codec.decode(encoded);
    } on Object {
      await _deleteDocument();
      return null;
    }
  }

  @override
  Future<void> save(TerminalResumeDescriptor descriptor) async {
    final String encoded;
    try {
      encoded = _codec.encode(descriptor);
    } on Object {
      throw const TerminalResumeRepositoryException(
        kind: TerminalResumeRepositoryFailureKind.invalidData,
      );
    }

    try {
      await _storage.write(key: documentKey, value: encoded);
    } on Object {
      throw const TerminalResumeRepositoryException(
        kind: TerminalResumeRepositoryFailureKind.writeFailed,
      );
    }
  }

  @override
  Future<void> clear() {
    return _deleteDocument();
  }

  Future<String?> _readDocument() async {
    try {
      return await _storage.read(key: documentKey);
    } on Object {
      throw const TerminalResumeRepositoryException(
        kind: TerminalResumeRepositoryFailureKind.readFailed,
      );
    }
  }

  Future<void> _deleteDocument() async {
    try {
      await _storage.delete(key: documentKey);
    } on Object {
      throw const TerminalResumeRepositoryException(
        kind: TerminalResumeRepositoryFailureKind.deleteFailed,
      );
    }
  }
}
