import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/services/quick_commands/quick_command_codec.dart';
import 'package:telemux/services/quick_commands/quick_command_repository.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

void main() {
  group('SecureQuickCommandRepository', () {
    test('empty storage loads four empty slots', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
      final SecureQuickCommandRepository repository = _repository(storage);

      final List<QuickCommand> commands = await repository.loadCommands();

      expect(commands, hasLength(4));
      expect(
        commands.map((QuickCommand command) => command.slot),
        <int>[1, 2, 3, 4],
      );
      expect(commands.every((QuickCommand command) => command.isEmpty), isTrue);
      expect(storage.readKeys, <String>[telemuxQuickCommandsDocumentKey]);
    });

    test('saveCommand replaces one slot and persists all four', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient();
      final SecureQuickCommandRepository repository = _repository(storage);

      await repository.saveCommand(
        const QuickCommand(slot: 2, text: 'echo hi', label: 'Hi'),
      );

      final List<QuickCommand> commands = await repository.loadCommands();
      expect(commands[1].text, 'echo hi');
      expect(commands[1].label, 'Hi');
      expect(commands[0].isEmpty, isTrue);
      expect(commands[2].isEmpty, isTrue);
      expect(commands[3].isEmpty, isTrue);
      expect(storage.writeKeys, <String>[telemuxQuickCommandsDocumentKey]);
    });

    test('sparse stored document pads missing slots to empty', () async {
      final String encoded = const JsonQuickCommandCodec().encodeCommands(
        <QuickCommand>[
          const QuickCommand(slot: 3, text: 'three'),
        ],
      );
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        document: encoded,
      );
      final SecureQuickCommandRepository repository = _repository(storage);

      final List<QuickCommand> commands = await repository.loadCommands();

      expect(commands, hasLength(4));
      expect(commands[2].text, 'three');
      expect(commands[0].isEmpty, isTrue);
      expect(commands[1].isEmpty, isTrue);
      expect(commands[3].isEmpty, isTrue);
    });

    test('corrupt document fails closed without leaking text', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        document: '{"version":1,"commands":[{"slot":9,"text":"leak-secret-cmd"}]}',
      );
      final SecureQuickCommandRepository repository = _repository(storage);

      final QuickCommandRepositoryException error =
          await _captureFailure(repository.loadCommands());

      expect(error.kind, QuickCommandRepositoryFailureKind.invalidData);
      _expectSanitized(error);
    });

    test('read failures map to sanitized readFailed', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        readFailure: StateError('leak-secret-cmd at /home/me'),
      );
      final SecureQuickCommandRepository repository = _repository(storage);

      final QuickCommandRepositoryException error =
          await _captureFailure(repository.loadCommands());

      expect(error.kind, QuickCommandRepositoryFailureKind.readFailed);
      _expectSanitized(error);
    });

    test('write failures map to sanitized writeFailed', () async {
      final _FakeSecureStorageClient storage = _FakeSecureStorageClient(
        writeFailure: StateError('leak-secret-cmd at /home/me'),
      );
      final SecureQuickCommandRepository repository = _repository(storage);

      final QuickCommandRepositoryException error = await _captureFailure(
        repository.saveCommand(
          const QuickCommand(slot: 1, text: 'leak-secret-cmd'),
        ),
      );

      expect(error.kind, QuickCommandRepositoryFailureKind.writeFailed);
      _expectSanitized(error);
    });
  });

  group('InMemoryQuickCommandRepository', () {
    test('defaults to four empty slots and saves in place', () async {
      final InMemoryQuickCommandRepository repository =
          InMemoryQuickCommandRepository();

      final List<QuickCommand> initial = await repository.loadCommands();
      expect(initial, hasLength(4));
      expect(initial.every((QuickCommand command) => command.isEmpty), isTrue);

      await repository.saveCommand(
        const QuickCommand(slot: 1, text: 'ls'),
      );

      final List<QuickCommand> updated = await repository.loadCommands();
      expect(updated[0].text, 'ls');
      expect(updated[1].isEmpty, isTrue);
    });

    test('seeds from initial commands padded to four slots', () async {
      final InMemoryQuickCommandRepository repository =
          InMemoryQuickCommandRepository(
        initialCommands: <QuickCommand>[
          const QuickCommand(slot: 2, text: 'echo hi'),
        ],
      );

      final List<QuickCommand> commands = await repository.loadCommands();
      expect(commands, hasLength(4));
      expect(commands[1].text, 'echo hi');
    });
  });
}

SecureQuickCommandRepository _repository(_FakeSecureStorageClient storage) {
  return SecureQuickCommandRepository(
    storage: storage,
    codec: const JsonQuickCommandCodec(),
  );
}

Future<QuickCommandRepositoryException> _captureFailure<T>(
  Future<T> future,
) async {
  try {
    await future;
  } on QuickCommandRepositoryException catch (error) {
    return error;
  }

  fail('Expected QuickCommandRepositoryException');
}

void _expectSanitized(QuickCommandRepositoryException error) {
  final String message = error.toString();
  expect(message, isNot(contains('leak-secret-cmd')));
  expect(message, isNot(contains('/home/me')));
  expect(message, isNot(contains(telemuxQuickCommandsDocumentKey)));
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  _FakeSecureStorageClient({
    this.document,
    Object? readFailure,
    Object? writeFailure,
  })  : _readFailure = readFailure,
        _writeFailure = writeFailure;

  String? document;
  final Object? _readFailure;
  final Object? _writeFailure;
  final List<String> readKeys = <String>[];
  final List<String> writeKeys = <String>[];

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
    document = null;
  }
}
