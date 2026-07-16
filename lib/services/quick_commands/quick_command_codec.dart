import 'dart:convert';

import 'package:telemux/models/quick_command.dart';

abstract interface class QuickCommandCodec {
  String encodeCommands(List<QuickCommand> commands);

  List<QuickCommand> decodeCommands(String encoded);
}

enum QuickCommandCodecFailureKind {
  malformedJson,
  malformedDocument,
  invalidSlot,
}

final class QuickCommandCodecException implements Exception {
  const QuickCommandCodecException({required this.kind});

  final QuickCommandCodecFailureKind kind;

  @override
  String toString() {
    // Never include command text, only the failure kind.
    return 'Quick command codec failed: ${kind.name}';
  }
}

final class JsonQuickCommandCodec implements QuickCommandCodec {
  const JsonQuickCommandCodec();

  static const int _version = 1;
  static const int _minSlot = 1;
  static const int _maxSlot = 4;

  @override
  String encodeCommands(List<QuickCommand> commands) {
    final List<Map<String, Object?>> encodedCommands = commands.map(
      (QuickCommand command) {
        return <String, Object?>{
          'slot': command.slot,
          'text': command.text,
          'label': command.label,
          'sendEnterAfter': command.sendEnterAfter,
        };
      },
    ).toList(growable: false);

    return jsonEncode(
      <String, Object?>{
        'version': _version,
        'commands': encodedCommands,
      },
    );
  }

  @override
  List<QuickCommand> decodeCommands(String encoded) {
    final Object? decoded = _decodeJson(encoded);
    final Map<String, Object?> document = _readMap(decoded);

    final Object? version = document['version'];
    if (version is! int || version != _version) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedDocument,
      );
    }

    final Object? commandsValue = document['commands'];
    if (commandsValue is! List<Object?>) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedDocument,
      );
    }

    final List<QuickCommand> commands = <QuickCommand>[];
    final Set<int> seenSlots = <int>{};
    for (final Object? entry in commandsValue) {
      final QuickCommand command = _readCommand(entry);
      if (!seenSlots.add(command.slot)) {
        throw const QuickCommandCodecException(
          kind: QuickCommandCodecFailureKind.invalidSlot,
        );
      }
      commands.add(command);
    }

    commands.sort((QuickCommand a, QuickCommand b) => a.slot.compareTo(b.slot));

    return List<QuickCommand>.unmodifiable(commands);
  }

  Object? _decodeJson(String encoded) {
    try {
      return jsonDecode(encoded) as Object?;
    } on FormatException {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedJson,
      );
    }
  }

  Map<String, Object?> _readMap(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedDocument,
      );
    }

    final Map<String, Object?> result = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      final Object? key = entry.key;
      if (key is! String) {
        throw const QuickCommandCodecException(
          kind: QuickCommandCodecFailureKind.malformedDocument,
        );
      }

      result[key] = entry.value;
    }

    return result;
  }

  QuickCommand _readCommand(Object? value) {
    final Map<String, Object?> command = _readMap(value);
    final int slot = _readSlot(command);
    final String text = _readString(command, 'text');
    final String label = _readString(command, 'label');
    final bool sendEnterAfter = _readBool(command, 'sendEnterAfter');

    return QuickCommand(
      slot: slot,
      text: text,
      label: label,
      sendEnterAfter: sendEnterAfter,
    );
  }

  int _readSlot(Map<String, Object?> command) {
    final Object? slotValue = command['slot'];
    if (slotValue is! int) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedDocument,
      );
    }

    if (slotValue < _minSlot || slotValue > _maxSlot) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.invalidSlot,
      );
    }

    return slotValue;
  }

  String _readString(Map<String, Object?> command, String fieldName) {
    final Object? fieldValue = command[fieldName];
    if (fieldValue is! String) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedDocument,
      );
    }

    return fieldValue;
  }

  bool _readBool(Map<String, Object?> command, String fieldName) {
    final Object? fieldValue = command[fieldName];
    if (fieldValue is! bool) {
      throw const QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.malformedDocument,
      );
    }

    return fieldValue;
  }
}
