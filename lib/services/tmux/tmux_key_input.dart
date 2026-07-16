enum TmuxKeyModifier {
  control,
  alt,
  shift,
}

enum TmuxSpecialKey {
  escape('Escape'),
  enter('Enter'),
  tab('Tab'),
  backspace('BSpace'),
  up('Up'),
  down('Down'),
  left('Left'),
  right('Right'),
  home('Home'),
  end('End'),
  pageUp('PageUp'),
  pageDown('PageDown'),
  delete('Delete');

  const TmuxSpecialKey(this.tmuxName);

  final String tmuxName;
}

final class TmuxKeyChord {
  const TmuxKeyChord({
    required this.key,
    this.control = false,
    this.alt = false,
    this.shift = false,
  });

  factory TmuxKeyChord.special(
    TmuxSpecialKey key, {
    bool control = false,
    bool alt = false,
    bool shift = false,
  }) {
    return TmuxKeyChord(
      key: key.tmuxName,
      control: control,
      alt: alt,
      shift: shift,
    );
  }

  factory TmuxKeyChord.character(
    String character, {
    bool control = false,
    bool alt = false,
  }) {
    if (character.runes.length != 1) {
      throw const TmuxKeyInputException(
        kind: TmuxKeyInputFailureKind.invalidCharacter,
      );
    }

    return TmuxKeyChord(
      key: character,
      control: control,
      alt: alt,
    );
  }

  final String key;
  final bool control;
  final bool alt;
  final bool shift;

  String toTmuxKeyName() {
    final List<String> parts = <String>[];
    if (control) {
      parts.add('C');
    }
    if (alt) {
      parts.add('M');
    }
    if (shift) {
      parts.add('S');
    }

    parts.add(_normalizedKey());
    return parts.join('-');
  }

  String _normalizedKey() {
    if (control || alt) {
      return key.length == 1 ? key.toLowerCase() : key;
    }

    return key;
  }
}

enum TmuxKeyInputFailureKind {
  invalidCharacter,
}

final class TmuxKeyInputException implements Exception {
  const TmuxKeyInputException({
    required this.kind,
  });

  final TmuxKeyInputFailureKind kind;

  @override
  String toString() {
    return 'Tmux key input failed: ${kind.name}';
  }
}
