import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';

void main() {
  group('QuickCommand', () {
    test('displayLabel prefers the explicit label', () {
      const QuickCommand command = QuickCommand(
        slot: 1,
        text: 'git status --short',
        label: 'Status',
      );

      expect(command.displayLabel, 'Status');
    });

    test('displayLabel derives from the first line of text when unlabeled', () {
      const QuickCommand command = QuickCommand(
        slot: 1,
        text: 'echo hi\nsecond line',
      );

      expect(command.displayLabel, 'echo hi');
    });

    test('displayLabel truncates long derived labels with an ellipsis', () {
      const QuickCommand command = QuickCommand(
        slot: 1,
        text: 'systemctl restart everything',
      );

      expect(command.displayLabel, 'systemctl…');
      expect(command.displayLabel.length, 10);
    });

    test('isEmpty is true for whitespace-only text', () {
      const QuickCommand command = QuickCommand(slot: 2, text: '   \n  ');

      expect(command.isEmpty, isTrue);
      expect(QuickCommand.empty(3).isEmpty, isTrue);
    });

    test('copyWith preserves slot and overrides fields', () {
      const QuickCommand command = QuickCommand(slot: 4, text: 'a');

      final QuickCommand updated = command.copyWith(
        text: 'b',
        sendEnterAfter: false,
      );

      expect(updated.slot, 4);
      expect(updated.text, 'b');
      expect(updated.sendEnterAfter, isFalse);
    });

    test('value equality over all four fields', () {
      const QuickCommand a = QuickCommand(slot: 1, text: 'ls', label: 'List');
      const QuickCommand b = QuickCommand(slot: 1, text: 'ls', label: 'List');
      const QuickCommand c = QuickCommand(slot: 1, text: 'lsblk', label: 'List');

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });

    test('toString never leaks the command text', () {
      const String secret = 'rm -rf /secret/path';
      const QuickCommand command = QuickCommand(slot: 1, text: secret);

      expect(command.toString(), isNot(contains(secret)));
      expect(command.toString(), contains('hasText: true'));
    });
  });
}
