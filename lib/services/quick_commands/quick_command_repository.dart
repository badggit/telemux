import 'package:telemux/models/quick_command.dart';
import 'package:telemux/services/quick_commands/quick_command_codec.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';

const String telemuxQuickCommandsDocumentKey = 'telemux.quick_commands.v1';

const int quickCommandSlotCount = 4;

enum QuickCommandRepositoryFailureKind {
  readFailed,
  writeFailed,
  invalidData,
}

final class QuickCommandRepositoryException implements Exception {
  const QuickCommandRepositoryException({required this.kind});

  final QuickCommandRepositoryFailureKind kind;

  @override
  String toString() {
    // Never include command text, only the failure kind.
    return 'Quick command repository failed: ${kind.name}';
  }
}

abstract interface class QuickCommandRepository {
  // Always returns exactly 4 entries, slots 1..4, gaps padded to empty.
  Future<List<QuickCommand>> loadCommands();

  // Replaces the entry at command.slot and persists all 4 slots.
  Future<void> saveCommand(QuickCommand command);
}

// Pads a decoded, possibly-sparse command list into the canonical 4-slot list.
List<QuickCommand> padQuickCommandSlots(List<QuickCommand> commands) {
  final Map<int, QuickCommand> bySlot = <int, QuickCommand>{
    for (final QuickCommand command in commands) command.slot: command,
  };

  return List<QuickCommand>.generate(
    quickCommandSlotCount,
    (int index) {
      final int slot = index + 1;
      return bySlot[slot] ?? QuickCommand.empty(slot);
    },
    growable: false,
  );
}

final class SecureQuickCommandRepository implements QuickCommandRepository {
  const SecureQuickCommandRepository({
    required SecureStorageClient storage,
    required QuickCommandCodec codec,
    this.documentKey = telemuxQuickCommandsDocumentKey,
  })  : _storage = storage,
        _codec = codec;

  final SecureStorageClient _storage;
  final QuickCommandCodec _codec;
  final String documentKey;

  @override
  Future<List<QuickCommand>> loadCommands() async {
    return List<QuickCommand>.unmodifiable(await _readCommands());
  }

  @override
  Future<void> saveCommand(QuickCommand command) async {
    final List<QuickCommand> commands = List<QuickCommand>.of(
      await _readCommands(),
    );
    final int index = command.slot - 1;
    if (index < 0 || index >= commands.length) {
      throw const QuickCommandRepositoryException(
        kind: QuickCommandRepositoryFailureKind.invalidData,
      );
    }

    commands[index] = command;
    await _writeCommands(commands);
  }

  Future<List<QuickCommand>> _readCommands() async {
    final String? encoded;
    try {
      encoded = await _storage.read(key: documentKey);
    } on Object {
      throw const QuickCommandRepositoryException(
        kind: QuickCommandRepositoryFailureKind.readFailed,
      );
    }

    if (encoded == null) {
      return padQuickCommandSlots(const <QuickCommand>[]);
    }

    try {
      return padQuickCommandSlots(_codec.decodeCommands(encoded));
    } on Object {
      throw const QuickCommandRepositoryException(
        kind: QuickCommandRepositoryFailureKind.invalidData,
      );
    }
  }

  Future<void> _writeCommands(List<QuickCommand> commands) async {
    final String encoded;
    try {
      encoded = _codec.encodeCommands(commands);
    } on Object {
      throw const QuickCommandRepositoryException(
        kind: QuickCommandRepositoryFailureKind.invalidData,
      );
    }

    try {
      await _storage.write(key: documentKey, value: encoded);
    } on Object {
      throw const QuickCommandRepositoryException(
        kind: QuickCommandRepositoryFailureKind.writeFailed,
      );
    }
  }
}

final class InMemoryQuickCommandRepository implements QuickCommandRepository {
  InMemoryQuickCommandRepository({
    List<QuickCommand>? initialCommands,
    this.loadFailure,
    this.saveFailure,
  }) : _commands = padQuickCommandSlots(
          initialCommands ?? const <QuickCommand>[],
        );

  final List<QuickCommand> _commands;
  final Object? loadFailure;
  final Object? saveFailure;

  @override
  Future<List<QuickCommand>> loadCommands() async {
    final Object? failure = loadFailure;
    if (failure != null) {
      throw failure;
    }

    return List<QuickCommand>.unmodifiable(_commands);
  }

  @override
  Future<void> saveCommand(QuickCommand command) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    final int index = command.slot - 1;
    if (index < 0 || index >= _commands.length) {
      throw const QuickCommandRepositoryException(
        kind: QuickCommandRepositoryFailureKind.invalidData,
      );
    }

    _commands[index] = command;
  }
}
