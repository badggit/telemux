import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/direct_input_stream_controller.dart';

// Zero-width space the controller keeps in the field to detect backspace.
const String _sentinel = '​';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DirectInputStreamController', () {
    late List<String> literals;
    late List<String> specials;
    late DateTime now;
    late DirectInputStreamController controller;

    setUp(() {
      literals = <String>[];
      specials = <String>[];
      now = DateTime(2026, 7, 5, 1, 34);
      controller = DirectInputStreamController(
        onLiteral: literals.add,
        onSpecialKey: specials.add,
        clock: () => now,
      );
    });

    tearDown(() {
      controller.dispose();
    });

    test('constructor arms the zero-width sentinel', () {
      expect(controller.textController.text, _sentinel);
      expect(controller.isComposing, isFalse);
    });

    test('committing a literal emits it and re-arms the sentinel', () {
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}a',
        selection: TextSelection.collapsed(offset: 2),
      );

      controller.handleChange();

      expect(literals, <String>['a']);
      expect(specials, isEmpty);
      expect(controller.textController.text, _sentinel);
    });

    test('emptying the field emits BSpace and re-arms the sentinel', () {
      controller.textController.value = const TextEditingValue(text: '');

      controller.handleChange();

      expect(specials, <String>['BSpace']);
      expect(literals, isEmpty);
      expect(controller.textController.text, _sentinel);
    });

    test('control + single letter emits the tmux chord and clears control', () {
      controller.control = true;
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}c',
        selection: TextSelection.collapsed(offset: 2),
      );

      controller.handleChange();

      expect(specials, <String>['C-c']);
      expect(literals, isEmpty);
      expect(controller.control, isFalse);
    });

    test('a held modifier is consumed by a non-letter literal without a chord',
        () {
      controller.control = true;
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}1',
        selection: TextSelection.collapsed(offset: 2),
      );

      controller.handleChange();

      // A digit cannot form a C-<letter> chord, so it commits as a bare literal
      // and still consumes the pending modifier so it cannot leak onward.
      expect(literals, <String>['1']);
      expect(specials, isEmpty);
      expect(controller.control, isFalse);
    });

    test('control and alt together produce the combined C-M chord', () {
      controller.control = true;
      controller.alt = true;
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}a',
        selection: TextSelection.collapsed(offset: 2),
      );

      controller.handleChange();

      expect(specials, <String>['C-M-a']);
      expect(controller.control, isFalse);
      expect(controller.alt, isFalse);
    });

    test('overlap-trim sends only the composing prefix on IME re-commit', () {
      // While composing "he" the controller records but does not commit it.
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}he',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3),
      );
      controller.handleChange();

      expect(controller.isComposing, isTrue);
      expect(literals, isEmpty);

      // The IME then re-commits a growing prefix "hell" starting with "he".
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}hell',
        selection: TextSelection.collapsed(offset: 5),
      );
      controller.handleChange();

      expect(literals, <String>['he']);
      expect(controller.isComposing, isFalse);
    });

    test('a modifier held through composing intercepts the letter at once', () {
      controller.control = true;
      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}a',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 1, end: 2),
      );

      controller.handleChange();

      expect(specials, <String>['C-a']);
      expect(controller.control, isFalse);
      expect(controller.textController.text, _sentinel);
    });

    test('a recent hardware key suppresses the paired text change', () {
      controller.markHardwareHandled();
      now = now.add(const Duration(milliseconds: 50));

      controller.textController.value = const TextEditingValue(
        text: '${_sentinel}x',
        selection: TextSelection.collapsed(offset: 2),
      );
      controller.handleChange();

      expect(literals, isEmpty);
      expect(specials, isEmpty);
      expect(controller.textController.text, _sentinel);
    });

    test('the hardware de-dup window expires after 100 ms', () {
      controller.markHardwareHandled();

      now = now.add(const Duration(milliseconds: 99));
      expect(controller.recentHardwareHandled(), isTrue);

      now = now.add(const Duration(milliseconds: 1));
      expect(controller.recentHardwareHandled(), isFalse);
    });

    test('handleSubmitted emits Enter and re-arms the sentinel', () {
      controller.handleSubmitted();

      expect(specials, <String>['Enter']);
      expect(controller.textController.text, _sentinel);
    });

    test('handleSubmitted is suppressed when a hardware key was just handled',
        () {
      controller.markHardwareHandled();
      now = now.add(const Duration(milliseconds: 50));

      controller.handleSubmitted();

      expect(specials, isEmpty);
    });
  });
}
