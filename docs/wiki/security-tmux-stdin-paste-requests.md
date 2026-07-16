# Tmux Stdin Paste Requests

## Overview

TeleMux uses stdin-oriented tmux paste requests so pasted terminal text does not appear in generated shell command strings. The request command contains only tmux control data, while the paste payload is carried separately as UTF-8 bytes for the SSH paste executor to write to stdin.

## Where it lives

- `lib/services/tmux/tmux_commands.dart:4` defines `TmuxStdinCommand`.
- `lib/services/tmux/tmux_commands.dart:15` defines `TmuxPasteRequest`.
- `lib/services/tmux/tmux_commands.dart:644` defines `TmuxCommands.buildPasteRequest`.
- `test/services/tmux/tmux_commands_test.dart:1228` covers the stdin paste request path.
- `docs/reports/2026-07-02-13-40-agent1-paste-stdin-design.md` records the detailed design rationale.

## How it works

`TmuxCommands.buildPasteRequest(target, text, bracketedPaste: true)` returns a `TmuxPasteRequest` with:

- `command`: a tmux command string shaped as `tmux load-buffer -b '<buffer>' - && tmux paste-buffer -d [-p] -b '<buffer>' -t '<target>'`;
- `stdinBytes`: an immutable UTF-8 byte list derived from the pasted text;
- `bufferName`: the generated `telemux-` tmux buffer name;
- `target`: the original tmux target string;
- `bracketedPaste`: whether `paste-buffer -p` is used;
- `sensitive`: `true` by default.

The command string must not include raw pasted text, base64 pasted text, or any reversible pasted payload representation. Tests assert that shell metacharacter examples and UTF-8 payload snippets stay out of the command string and that the same generated buffer name is used by both `load-buffer` and `paste-buffer`.

## How to use it

Build a request before executing the tmux paste over SSH:

```dart
final request = TmuxCommands.buildPasteRequest('%1', pastedText);
```

The fake-tested SSH paste executor should:

1. execute `request.command`;
2. write `request.stdinBytes` to SSH exec stdin;
3. close or half-close stdin so `tmux load-buffer -` receives EOF;
4. collect result metadata without logging payload bytes, target metadata, or full sensitive command details.

Use `bracketedPaste: false` only when an older tmux version cannot support `paste-buffer -p`.

## Constraints and gotchas

- `loadBufferAndPaste` is a legacy compatibility helper that still embeds a base64 payload in a shell command string. It must not be wired into production sensitive paste handling.
- The stdin request API is only the command-builder layer. Confidentiality also depends on the SSH paste executor honoring `sensitive`, writing bytes through stdin, closing stdin safely, and avoiding payload-bearing logs or exceptions.
- `target`, `bufferName`, and command strings are sensitive-adjacent because tmux names may reveal user workflow metadata.
- `dartssh2 2.18.0` exec stdin and EOF behavior was checked from local package sources for the minimal `DartSsh2ExecClient` adapter, but end-to-end SSH/tmux runtime verification is still pending.

## Related

- [Tmux Paste SSH Executor](./security-tmux-paste-ssh-executor.md)
- [Sensitive Data Redaction](./security-sensitive-data-redaction.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
