# Terminal ANSI Rendering

## Overview

TeleMux has a small ANSI SGR parser for captured tmux pane content. It converts
captured text into local Flutter `TextSpan` styling for colors and simple text
attributes without introducing a terminal emulator, live streaming, persistence,
or external assets.

## Where it lives

- `lib/services/terminal/ansi_parser.dart:3` defines `AnsiStyle`.
- `lib/services/terminal/ansi_parser.dart:80` defines `AnsiSegment`.
- `lib/services/terminal/ansi_parser.dart:90` defines `AnsiParser`.
- `lib/services/terminal/tmux_pane_content_text_span.dart:5` defines `TmuxPaneContentTextSpanBuilder`.
- `lib/services/tmux/tmux_parser.dart:55` defines `TmuxPaneContent`.
- `test/services/terminal/ansi_parser_test.dart:6` covers parser behavior.
- `test/services/terminal/tmux_pane_content_text_span_test.dart:7` covers pane-content span building.

## How it works

`AnsiParser.parse(input)` scans CSI escape sequences. Supported SGR sequences
ending in `m` update the current `AnsiStyle`; unsupported CSI sequences are
omitted from segment text and do not change the active style.

Supported SGR behavior includes:

- full reset with `0` and empty SGR;
- bold, dim, italic, underline, and inverse;
- selective resets for bold/dim, italic, underline, inverse, foreground, and
  background;
- standard, bright, 256-color, and truecolor foreground/background values.

`AnsiParser.parseTextSpan(input, style: baseStyle)` returns a root `TextSpan`
with the base style and child spans for parsed segments. Child span styles carry
only local Flutter `TextStyle` values; no fonts or assets are fetched at
runtime.

`TmuxPaneContentTextSpanBuilder.build(content, style: baseStyle)` is the bridge
for captured pane content:

- when `content.hasAnsiCodes` is false, it returns a plain `TextSpan` from
  `content.lines.join('\n')`;
- when `content.hasAnsiCodes` is true, it parses `content.rawText` through
  `AnsiParser` so SGR style survives while escape text is omitted.

## How to use it

Use the builder in UI code that already has a `TmuxPaneContent`:

```dart
final span = const TmuxPaneContentTextSpanBuilder().build(
  content,
  style: const TextStyle(fontFamily: 'monospace'),
);
```

Render that span with a selectable rich text widget where possible. Plain
content can keep the existing simple selectable text path.

## Constraints and gotchas

- This is not a terminal emulator. Cursor movement, alternate screen state,
  live streaming, keyboard input, and scrollback persistence stay out of scope.
- Only SGR styling is interpreted. Unsupported CSI sequences are removed from
  rendered segment text rather than surfaced as raw escape text.
- Captured pane text is sensitive. Do not log parser input, rendered text,
  parser segments, raw ANSI, pane paths, commands, or generated spans.
- Parser failures must not expose terminal payloads. Current parser behavior is
  fake-tested to avoid throwing for malformed SGR-like input.
- `TmuxPaneContent.rawText` may contain terminal content. Reports and durable
  docs should use tiny synthetic examples only.

## Related

- [Tmux Workspace UI](./feature-tmux-workspace-ui.md)
- [Tmux Workspace Discovery](./security-tmux-workspace-discovery.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
