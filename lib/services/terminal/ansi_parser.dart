import 'package:flutter/material.dart';

class AnsiStyle {
  const AnsiStyle({
    this.foreground,
    this.background,
    this.bold = false,
    this.dim = false,
    this.italic = false,
    this.underline = false,
    this.inverse = false,
  });

  static const AnsiStyle plain = AnsiStyle();

  final Color? foreground;
  final Color? background;
  final bool bold;
  final bool dim;
  final bool italic;
  final bool underline;
  final bool inverse;

  AnsiStyle copyWith({
    Color? foreground,
    Color? background,
    bool? bold,
    bool? dim,
    bool? italic,
    bool? underline,
    bool? inverse,
    bool clearForeground = false,
    bool clearBackground = false,
  }) {
    return AnsiStyle(
      foreground: clearForeground ? null : foreground ?? this.foreground,
      background: clearBackground ? null : background ?? this.background,
      bold: bold ?? this.bold,
      dim: dim ?? this.dim,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      inverse: inverse ?? this.inverse,
    );
  }

  TextStyle toTextStyle() {
    final Color? textColor = inverse ? background : foreground;
    final Color? fillColor = inverse ? foreground : background;
    final Color? visibleTextColor = dim ? _dimmed(textColor) : textColor;

    return TextStyle(
      color: visibleTextColor,
      backgroundColor: fillColor,
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      decoration: underline ? TextDecoration.underline : TextDecoration.none,
    );
  }

  Color? _dimmed(Color? color) {
    if (color == null) {
      return null;
    }

    return Color.fromARGB(
      _colorChannel(color.a * 0.65),
      _colorChannel(color.r),
      _colorChannel(color.g),
      _colorChannel(color.b),
    );
  }

  int _colorChannel(double value) {
    final int channel = (value * 255.0).round();

    return channel.clamp(0, 255).toInt();
  }
}

class AnsiSegment {
  const AnsiSegment({
    required this.text,
    required this.style,
  });

  final String text;
  final AnsiStyle style;
}

class AnsiParser {
  const AnsiParser();

  static final RegExp _csiPattern = RegExp(r'\x1B\[([0-?]*)([ -/]*)([@-~])');
  static final RegExp _sgrParametersPattern = RegExp(r'^[0-9;]*$');

  static const List<Color> standardColors = <Color>[
    Color(0xFF000000),
    Color(0xFFCD3131),
    Color(0xFF0DBC79),
    Color(0xFFE5E510),
    Color(0xFF2472C8),
    Color(0xFFBC3FBC),
    Color(0xFF11A8CD),
    Color(0xFFE5E5E5),
  ];

  static const List<Color> brightColors = <Color>[
    Color(0xFF666666),
    Color(0xFFF14C4C),
    Color(0xFF23D18B),
    Color(0xFFF5F543),
    Color(0xFF3B8EEA),
    Color(0xFFD670D6),
    Color(0xFF29B8DB),
    Color(0xFFFFFFFF),
  ];

  // Segments become one TextSpan each and lay out in a single frame, so their
  // count has to be bounded here rather than by the capture byte budget: a
  // segment grows with escape density, not payload size, and the cheapest one
  // costs four bytes (ESC[m plus a character) -- a budget-sized capture can
  // therefore carry over a million of them. The limit is flat by design; the
  // render cost does not grow just because the user asked for more lines.
  // Past the limit the untouched remainder is emitted as one plain segment
  // with escapes stripped, so text is never hidden and control bytes never
  // reach the screen -- only the styling of the tail is given up.
  static const int maxSegments = 20000;

  List<AnsiSegment> parse(String input) {
    final List<AnsiSegment> segments = <AnsiSegment>[];
    AnsiStyle style = AnsiStyle.plain;
    int cursor = 0;
    bool capped = false;

    for (final RegExpMatch match in _csiPattern.allMatches(input)) {
      if (segments.length >= maxSegments) {
        capped = true;
        break;
      }

      if (match.start > cursor) {
        segments.add(
          AnsiSegment(
            text: input.substring(cursor, match.start),
            style: style,
          ),
        );
      }

      if (_isSupportedSgr(match)) {
        style = _applySgr(match.group(1) ?? '', style);
      }
      cursor = match.end;
    }

    if (cursor < input.length) {
      final String remainder = input.substring(cursor);

      segments.add(
        AnsiSegment(
          text: capped ? _stripEscapes(remainder) : remainder,
          style: capped ? AnsiStyle.plain : style,
        ),
      );
    }

    return segments;
  }

  // Cleans escape bytes from the capped remainder so no control byte reaches
  // the screen: whole CSI sequences go first, then any lone ESC (0x1B) that
  // was not part of one -- stripping the sequences first keeps their ESC from
  // being double-counted while still catching a stray ESC on its own.
  String _stripEscapes(String value) {
    return value.replaceAll(_csiPattern, '').replaceAll('\x1B', '');
  }

  TextSpan parseTextSpan(String input, {TextStyle? style}) {
    return TextSpan(
      style: style,
      children: parse(input).map((AnsiSegment segment) {
        return TextSpan(
          text: segment.text,
          style: segment.style.toTextStyle(),
        );
      }).toList(),
    );
  }

  bool _isSupportedSgr(RegExpMatch match) {
    final String parameters = match.group(1) ?? '';
    final String intermediates = match.group(2) ?? '';
    final String finalByte = match.group(3) ?? '';

    return finalByte == 'm' &&
        intermediates.isEmpty &&
        _sgrParametersPattern.hasMatch(parameters);
  }

  AnsiStyle _applySgr(String parameters, AnsiStyle current) {
    final List<int> codes = parameters.isEmpty
        ? <int>[0]
        : parameters
            .split(';')
            .map((String value) => int.tryParse(value) ?? 0)
            .toList();
    AnsiStyle style = current;
    int index = 0;

    while (index < codes.length) {
      final int code = codes[index];

      if (code == 0) {
        style = AnsiStyle.plain;
      } else if (code == 1) {
        style = style.copyWith(bold: true);
      } else if (code == 2) {
        style = style.copyWith(dim: true);
      } else if (code == 3) {
        style = style.copyWith(italic: true);
      } else if (code == 4) {
        style = style.copyWith(underline: true);
      } else if (code == 7) {
        style = style.copyWith(inverse: true);
      } else if (code == 22) {
        style = style.copyWith(bold: false, dim: false);
      } else if (code == 23) {
        style = style.copyWith(italic: false);
      } else if (code == 24) {
        style = style.copyWith(underline: false);
      } else if (code == 27) {
        style = style.copyWith(inverse: false);
      } else if (code >= 30 && code <= 37) {
        style = style.copyWith(foreground: standardColors[code - 30]);
      } else if (code == 38) {
        final _ExtendedColorResult result = _readExtendedColor(codes, index);
        if (result.color != null) {
          style = style.copyWith(foreground: result.color);
          index = result.nextIndex;
        }
      } else if (code == 39) {
        style = style.copyWith(clearForeground: true);
      } else if (code >= 40 && code <= 47) {
        style = style.copyWith(background: standardColors[code - 40]);
      } else if (code == 48) {
        final _ExtendedColorResult result = _readExtendedColor(codes, index);
        if (result.color != null) {
          style = style.copyWith(background: result.color);
          index = result.nextIndex;
        }
      } else if (code == 49) {
        style = style.copyWith(clearBackground: true);
      } else if (code >= 90 && code <= 97) {
        style = style.copyWith(foreground: brightColors[code - 90]);
      } else if (code >= 100 && code <= 107) {
        style = style.copyWith(background: brightColors[code - 100]);
      }

      index += 1;
    }

    return _isPlain(style) ? AnsiStyle.plain : style;
  }

  bool _isPlain(AnsiStyle style) {
    return style.foreground == null &&
        style.background == null &&
        !style.bold &&
        !style.dim &&
        !style.italic &&
        !style.underline &&
        !style.inverse;
  }

  _ExtendedColorResult _readExtendedColor(List<int> codes, int start) {
    if (start + 2 >= codes.length) {
      return _ExtendedColorResult(color: null, nextIndex: start);
    }

    if (codes[start + 1] == 5) {
      return _ExtendedColorResult(
        color: _colorFrom256(codes[start + 2]),
        nextIndex: start + 2,
      );
    }

    if (codes[start + 1] == 2 && start + 4 < codes.length) {
      return _ExtendedColorResult(
        color: Color.fromARGB(
          255,
          _clampColorChannel(codes[start + 2]),
          _clampColorChannel(codes[start + 3]),
          _clampColorChannel(codes[start + 4]),
        ),
        nextIndex: start + 4,
      );
    }

    return _ExtendedColorResult(color: null, nextIndex: start);
  }

  Color _colorFrom256(int index) {
    if (index < 0 || index > 255) {
      return const Color(0xFFFFFFFF);
    }
    if (index < 8) {
      return standardColors[index];
    }
    if (index < 16) {
      return brightColors[index - 8];
    }
    if (index >= 232) {
      final int level = 8 + ((index - 232) * 10);
      return Color.fromARGB(255, level, level, level);
    }

    final int colorIndex = index - 16;
    const List<int> levels = <int>[0, 95, 135, 175, 215, 255];
    final int red = levels[colorIndex ~/ 36];
    final int green = levels[(colorIndex % 36) ~/ 6];
    final int blue = levels[colorIndex % 6];

    return Color.fromARGB(255, red, green, blue);
  }

  int _clampColorChannel(int value) {
    return value.clamp(0, 255).toInt();
  }
}

class _ExtendedColorResult {
  const _ExtendedColorResult({
    required this.color,
    required this.nextIndex,
  });

  final Color? color;
  final int nextIndex;
}
