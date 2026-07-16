import 'package:flutter/material.dart';
import 'package:telemux/services/terminal/ansi_parser.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';

final class TmuxPaneContentTextSpanBuilder {
  const TmuxPaneContentTextSpanBuilder({
    this.parser = const AnsiParser(),
  });

  final AnsiParser parser;

  TextSpan build(TmuxPaneContent content, {TextStyle? style}) {
    if (!content.hasAnsiCodes) {
      return TextSpan(
        text: content.lines.join('\n'),
        style: style,
      );
    }

    return parser.parseTextSpan(content.rawText, style: style);
  }
}
