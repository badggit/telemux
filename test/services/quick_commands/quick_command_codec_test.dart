import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/services/quick_commands/quick_command_codec.dart';

void main() {
  group('JsonQuickCommandCodec', () {
    const JsonQuickCommandCodec codec = JsonQuickCommandCodec();

    test('encodes and decodes commands in slot order', () {
      final List<QuickCommand> commands = <QuickCommand>[
        const QuickCommand(slot: 3, text: 'three', label: 'C', sendEnterAfter: false),
        const QuickCommand(slot: 1, text: 'one', label: 'A'),
        const QuickCommand(slot: 4, text: 'four'),
        const QuickCommand(slot: 2, text: 'two', label: 'B'),
      ];

      final List<QuickCommand> decoded = codec.decodeCommands(
        codec.encodeCommands(commands),
      );

      expect(
        decoded.map((QuickCommand command) => command.slot),
        <int>[1, 2, 3, 4],
      );
      expect(decoded[0].text, 'one');
      expect(decoded[2].sendEnterAfter, isFalse);
      expect(decoded[2].label, 'C');
    });

    test('decoding a sparse document returns only the present slots', () {
      final String encoded = codec.encodeCommands(<QuickCommand>[
        const QuickCommand(slot: 1, text: 'one'),
        const QuickCommand(slot: 3, text: 'three'),
      ]);

      final List<QuickCommand> decoded = codec.decodeCommands(encoded);

      expect(decoded, hasLength(2));
      expect(decoded.map((QuickCommand command) => command.slot), <int>[1, 3]);
    });

    test('rejects malformed JSON', () {
      expect(
        () => codec.decodeCommands('{not-json'),
        throwsA(
          isA<QuickCommandCodecException>().having(
            (QuickCommandCodecException error) => error.kind,
            'kind',
            QuickCommandCodecFailureKind.malformedJson,
          ),
        ),
      );
    });

    test('rejects out-of-range slots', () {
      for (final int slot in <int>[0, 5]) {
        expect(
          () => codec.decodeCommands(_document(<Map<String, Object?>>[
            <String, Object?>{
              'slot': slot,
              'text': 'x',
              'label': '',
              'sendEnterAfter': true,
            },
          ])),
          throwsA(
            isA<QuickCommandCodecException>().having(
              (QuickCommandCodecException error) => error.kind,
              'kind',
              QuickCommandCodecFailureKind.invalidSlot,
            ),
          ),
        );
      }
    });

    test('rejects duplicate slots', () {
      final String encoded = _document(<Map<String, Object?>>[
        <String, Object?>{
          'slot': 1,
          'text': 'a',
          'label': '',
          'sendEnterAfter': true,
        },
        <String, Object?>{
          'slot': 1,
          'text': 'b',
          'label': '',
          'sendEnterAfter': true,
        },
      ]);

      expect(
        () => codec.decodeCommands(encoded),
        throwsA(
          isA<QuickCommandCodecException>().having(
            (QuickCommandCodecException error) => error.kind,
            'kind',
            QuickCommandCodecFailureKind.invalidSlot,
          ),
        ),
      );
    });

    test('exception strings never leak command text', () {
      const String secret = 'rm -rf /leaked/path';
      final QuickCommandCodecException error = QuickCommandCodecException(
        kind: QuickCommandCodecFailureKind.invalidSlot,
      );

      expect(error.toString(), isNot(contains(secret)));
      expect(error.toString(), contains('invalidSlot'));
    });
  });
}

String _document(List<Map<String, Object?>> commands) {
  return jsonEncode(
    <String, Object?>{
      'version': 1,
      'commands': commands,
    },
  );
}
