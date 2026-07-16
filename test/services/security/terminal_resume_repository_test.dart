import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/terminal_resume_descriptor_codec.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';

void main() {
  final TerminalResumeDescriptor descriptor = TerminalResumeDescriptor(
    profileReference: 'connection-opaque-42',
    sessionId: r'$0',
    paneId: '%3',
  );

  group('SecureTerminalResumeRepository', () {
    test(
      'saves and loads a minimal descriptor at its opaque document key',
      () async {
        final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
        final SecureTerminalResumeRepository repository = _repository(storage);

        await repository.save(descriptor);
        final TerminalResumeDescriptor? loaded = await repository.load();

        expect(loaded, descriptor);
        expect(storage.writeKeys, <String>[telemuxTerminalResumeDocumentKey]);
        expect(storage.readKeys, <String>[telemuxTerminalResumeDocumentKey]);
        expect(storage.networkCalls, 0);
      },
    );

    test(
      'returns no intent for missing storage and clear is idempotent',
      () async {
        final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
        final SecureTerminalResumeRepository repository = _repository(storage);

        expect(await repository.load(), isNull);
        await repository.clear();
        await repository.clear();

        expect(storage.deleteKeys, <String>[
          telemuxTerminalResumeDocumentKey,
          telemuxTerminalResumeDocumentKey,
        ]);
        expect(storage.networkCalls, 0);
      },
    );

    test(
      'deletes malformed, future-version, missing, and noncanonical data',
      () async {
        for (final String document in <String>[
          '{malformed-output-secret-marker}',
          '{"version":2,"profileReference":"connection-opaque-42",'
              r'"sessionId":"$0","paneId":"%3",'
              '"mode":"livePane","unfinished":true}',
          '{"version":1,"profileReference":"connection-opaque-42",'
              r'"sessionId":"$0","paneId":"%3","mode":"livePane"}',
          '{"version":1,"profileReference":"connection-opaque-42",'
              '"sessionId":"not-canonical","paneId":"%3",'
              '"mode":"livePane","unfinished":true}',
        ]) {
          final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
            document: document,
          );
          final SecureTerminalResumeRepository repository = _repository(
            storage,
          );

          expect(await repository.load(), isNull);
          expect(storage.document, isNull);
          expect(storage.deleteKeys, <String>[
            telemuxTerminalResumeDocumentKey,
          ]);
          expect(storage.networkCalls, 0);
        }
      },
    );

    test('sanitizes storage exceptions', () async {
      final _FakeSecureStorageClient readStorage = _FakeSecureStorageClient(
        readFailure: StateError('storage-secret-marker /private/path'),
      );
      final _FakeSecureStorageClient writeStorage = _FakeSecureStorageClient(
        writeFailure: StateError('storage-secret-marker /private/path'),
      );
      final _FakeSecureStorageClient deleteStorage = _FakeSecureStorageClient(
        deleteFailure: StateError('storage-secret-marker /private/path'),
      );

      final TerminalResumeRepositoryException readError = await _captureFailure(
        _repository(readStorage).load(),
      );
      final TerminalResumeRepositoryException writeError =
          await _captureFailure(_repository(writeStorage).save(descriptor));
      final TerminalResumeRepositoryException deleteError =
          await _captureFailure(_repository(deleteStorage).clear());

      expect(readError.kind, TerminalResumeRepositoryFailureKind.readFailed);
      expect(writeError.kind, TerminalResumeRepositoryFailureKind.writeFailed);
      expect(
        deleteError.kind,
        TerminalResumeRepositoryFailureKind.deleteFailed,
      );
      _expectSanitized(readError);
      _expectSanitized(writeError);
      _expectSanitized(deleteError);
    });
  });
}

SecureTerminalResumeRepository _repository(_FakeSecureStorageClient storage) {
  return SecureTerminalResumeRepository(
    storage: storage,
    codec: const JsonTerminalResumeDescriptorCodec(),
  );
}

Future<TerminalResumeRepositoryException> _captureFailure<T>(
  Future<T> future,
) async {
  try {
    await future;
  } on TerminalResumeRepositoryException catch (error) {
    return error;
  }

  fail('Expected TerminalResumeRepositoryException');
}

void _expectSanitized(TerminalResumeRepositoryException error) {
  expect(error.toString(), isNot(contains('storage-secret-marker')));
  expect(error.toString(), isNot(contains('/private/path')));
  expect(error.toString(), isNot(contains(telemuxTerminalResumeDocumentKey)));
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  _FakeSecureStorageClient({
    String? document,
    Object? readFailure,
    Object? writeFailure,
    Object? deleteFailure,
  }) : this._(document, readFailure, writeFailure, deleteFailure);

  _FakeSecureStorageClient._(
    this.document,
    this._readFailure,
    this._writeFailure,
    this._deleteFailure,
  );

  String? document;
  final Object? _readFailure;
  final Object? _writeFailure;
  final Object? _deleteFailure;
  final List<String> readKeys = <String>[];
  final List<String> writeKeys = <String>[];
  final List<String> deleteKeys = <String>[];
  int networkCalls = 0;

  @override
  Future<String?> read({required String key}) async {
    readKeys.add(key);
    final Object? failure = _readFailure;
    if (failure != null) {
      throw failure;
    }

    return document;
  }

  @override
  Future<void> write({required String key, required String value}) async {
    writeKeys.add(key);
    final Object? failure = _writeFailure;
    if (failure != null) {
      throw failure;
    }

    document = value;
  }

  @override
  Future<void> delete({required String key}) async {
    deleteKeys.add(key);
    final Object? failure = _deleteFailure;
    if (failure != null) {
      throw failure;
    }

    document = null;
  }
}
