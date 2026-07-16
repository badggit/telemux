import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/tmux/tmux_key_input.dart';

void main() {
  group('TmuxKeyChord', () {
    test('formats named special keys', () {
      expect(
        TmuxKeyChord.special(TmuxSpecialKey.escape).toTmuxKeyName(),
        'Escape',
      );
      expect(
        TmuxKeyChord.special(TmuxSpecialKey.enter).toTmuxKeyName(),
        'Enter',
      );
      expect(
        TmuxKeyChord.special(TmuxSpecialKey.up).toTmuxKeyName(),
        'Up',
      );
    });

    test('formats modifier chords in tmux send-keys syntax', () {
      expect(
        TmuxKeyChord.character('C', control: true).toTmuxKeyName(),
        'C-c',
      );
      expect(
        TmuxKeyChord.character('x', control: true, alt: true).toTmuxKeyName(),
        'C-M-x',
      );
      expect(
        TmuxKeyChord.special(TmuxSpecialKey.tab, shift: true).toTmuxKeyName(),
        'S-Tab',
      );
      expect(
        TmuxKeyChord.special(
          TmuxSpecialKey.left,
          control: true,
          alt: true,
        ).toTmuxKeyName(),
        'C-M-Left',
      );
    });

    test('rejects multi-character literal chords', () {
      expect(
        () => TmuxKeyChord.character('ab'),
        throwsA(
          isA<TmuxKeyInputException>().having(
            (TmuxKeyInputException error) => error.kind,
            'kind',
            TmuxKeyInputFailureKind.invalidCharacter,
          ),
        ),
      );
    });

    test('sanitizes invalid key exceptions', () {
      final TmuxKeyInputException error = _captureFailure(
        () => TmuxKeyChord.character('secret-host.local'),
      );

      expect(error.toString(), 'Tmux key input failed: invalidCharacter');
      expect(error.toString(), isNot(contains('secret-host.local')));
    });
  });
}

TmuxKeyInputException _captureFailure(void Function() action) {
  try {
    action();
  } on TmuxKeyInputException catch (error) {
    return error;
  }

  fail('Expected TmuxKeyInputException');
}
