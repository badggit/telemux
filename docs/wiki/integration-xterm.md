# Xterm.dart Integration

## Overview

TeleMux adopts the pure-Dart terminal emulator package `xterm` (xterm.dart) to
render the streaming terminal. It is pinned to `4.0.0`, from TerminalStudio (the
same author as `dartssh2`). It provides the VT state machine (parser, cell grid,
primary + alternate screen, cursor addressing, scroll regions, wcwidth,
application-key modes, bracketed paste) that a byte stream needs and that the
classic SGR renderer lacks.

## Where it lives

- `pubspec.yaml` — `xterm: 4.0.0` (dependency) and `fake_async: ^1.3.1`
  (dev, for deterministic debounce tests).
- Consumed by the streaming terminal files (see
  [Streaming Terminal](./feature-streaming-terminal.md)).
- `lib/services/terminal/guarded_streaming_terminal.dart` — `GuardedStreamingTerminal`,
  the hardened `Terminal` subclass every streaming open actually uses.
- `test/services/terminal/guarded_streaming_terminal_test.dart` covers the guard;
  the `StreamingTerminalController guarded engine` group in
  `test/providers/streaming_terminal_provider_test.dart` pins that it is really
  installed.
- A one-time security audit is kept as local evidence at
  `docs/reports/2026-07-06-xterm-dependency-audit.md` (the `docs/reports/` folder
  is git-ignored).

## How it works — key 4.0.0 API

- `Terminal({int maxLines = 1000, void Function(String)? onOutput, void Function(int,int,int,int)? onResize, void Function(String code, List<String> args)? onPrivateOSC, TerminalTargetPlatform platform, ...})`.
- `Terminal.write(String data)` — takes a **String**, not bytes. dartssh2 emits
  `Uint8List`, so decode first (see gotchas).
- `onOutput` emits a **String** (encode to bytes before writing to SSH stdin).
- `Terminal.keyInput(TerminalKey key, {bool shift, bool alt, bool ctrl})` — note
  there is **no `mac` parameter**; mac behavior is set via the `platform` ctor arg.
  `keyInput` auto-forwards the produced bytes to `onOutput`.
- `Terminal.textInput(String)` is a pure pass-through to `onOutput` (so
  `textInput('\n')` emits exactly `0x0A`); `Terminal.paste(String)` adds
  bracketed-paste framing only when the remote enabled DECSET 2004.
- `Terminal.resize(int width, int height, [int? pixelWidth, int? pixelHeight])`.
- `TerminalView(Terminal terminal, {TerminalController? controller, TerminalStyle textStyle, ScrollController? scrollController, bool autoResize = true, TextInputType keyboardType, ...})` — `Terminal` is the first positional arg. `autoResize`
  measures the viewport and calls `Terminal.resize` → fires `onResize`.
  `TerminalStyle(fontSize: <double>)` is absolute; TeleMux uses
  `14.0 * fontScalePreset`. `TerminalController` handles selection only (no scroll
  API — use the `ScrollController`); it is a `ChangeNotifier` and must be disposed.

## TeleMux never instantiates a bare `Terminal`

Streaming terminals use `GuardedStreamingTerminal`
(`lib/services/terminal/guarded_streaming_terminal.dart`), a subclass of xterm's
`Terminal` installed by `StreamingTerminalController._createTerminal`. xterm
4.0.0 is a faithful VT emulator, and a faithful emulator honours sequences a
hostile host should not be allowed to use. Three of them were live defects:

| Sequence | Unguarded 4.0.0 behavior | Guard |
|---|---|---|
| `CSI 8 ; rows ; cols t` | allocates an attacker-sized buffer (OOM process kill) **and** relays outward as `onResize` → the remote picks the PTY geometry | remote-originated `resize` is **dropped** |
| `CSI Ps b` (repeat) | loops synchronously on the UI isolate — a ~34s ANR was reproduced | `count` clamped to `viewWidth * viewHeight` |
| truncated `CSI 38 m` | throws `RangeError` out of `Terminal.write` **before** `notifyListeners()`, freezing the view on stale content for the rest of the session | throw contained, repaint recovered |

**The guard sits AFTER parsing, and that is deliberate — do not "fix" it into an
input filter.** The stream layer buffers only an incomplete UTF-8 tail, so a
hostile host can split an escape sequence across two network reads and walk
straight through any per-chunk text filter. What it cannot do is stop the parser
from dispatching the reassembled sequence through the overridable methods, which
is where the guard lives. Origin is tracked by a `_remoteOrigin` flag held for
the duration of `write`, released in a `finally`; device-originated resize
(`TerminalView` autoResize → `Terminal.resize`) is outside that window and stays
live.

Diagnostics are **counters only** (`droppedRemoteResizeCount`,
`clampedRepeatCount`, `containedWriteFailureCount`). Remote bytes and the text of
exceptions raised while parsing them are never logged — the log is an
exfiltration path.

### Two accepted limitations, both pinned by tests

- **A resize raised from inside `notifyListeners()` is also dropped.**
  `Terminal.write` runs `_parser.write(data); notifyListeners();` as one unit and
  `_parser` is private, so there is no seam to narrow the flag window to the
  parse alone. Not a live defect: the bundled renderer only calls
  `markNeedsLayout()` during the notification and resizes later, during layout.
  A future synchronous listener that resizes inline would be silently
  misattributed as remote.
- **Containment means "rendering continues", NOT an atomic drop.** A write whose
  parse throws has already applied part of its effect; partial style state
  persists into the next write. The guarantee is that the view repaints and the
  session survives, not that the bad sequence left no trace.

## Security posture (verified in this repo's audit)

- **No network I/O** in the resolved package tree — transitive deps are
  `convert`, `meta`, `quiver`, `equatable`, `zmodem` (bring-your-own-io, no
  sockets). No `HttpClient`/`Socket`/`MethodChannel`/`dart:ffi` in `xterm/lib`.
- **OSC 52 (clipboard write/read) and OSC 8 (hyperlink) are NOT implemented.** The
  parser only special-cases OSC 0/1/2 (title/icon); everything else routes to
  `unknownOSC → onPrivateOSC`. TeleMux leaves `onPrivateOSC` null, so remote
  clipboard writes/reads and link-open are inert. A positive+negative guard proves
  this in `test/services/terminal/osc_clipboard_guard_test.dart`.
- **No `print`/`debugPrint` of terminal content** on the runtime path (the only
  active `print` is a codegen `main()` in `keytab_default.dart`).
- The only device-clipboard access is user-initiated (`Ctrl+Shift+C` copy Intent),
  never remote-driven.

## Constraints and gotchas (each verified this session)

- **`write` takes String → UTF-8 bridge is mandatory.** A naive per-chunk
  `utf8.decode` corrupts a multibyte codepoint split across two SSH chunks. Use a
  chunked `Utf8Decoder(allowMalformed: true)` (see `TerminalStreamBridge`). Do not
  "optimize" it away believing xterm buffers partial bytes — it takes a `String`.
- **Arrow application-cursor mode is gated on `appKeypadMode`, not DECCKM.** In
  xterm 4.0.0, writing DECCKM (`\x1b[?1h`) sets `cursorKeysMode` but the input
  handler ignores it; arrows switch to the application form (`\x1bOA`) only when
  `appKeypadMode` is on (DECKPAM `\x1b=` or `\x1b[?66h`). Most TUIs accept both
  arrow forms, but tests must toggle `\x1b=` to prove mode-correct encoding.
- **Riverpod 3.x + xterm lifecycle:** `ref` cannot be used inside `dispose()`
  ("Using ref when a widget is about to or has been unmounted is unsafe") — capture
  the notifier/controller in an `initState` field and call teardown on it. Also
  Riverpod 3.x no longer exports the `Override` type, so use a bare
  `overrides: [...]` list (no `<Override>` annotation) in `ProviderScope`.

## Update — 2026-07-10

- A `Terminal` is scoped to one PTY open. Re-open synchronously detaches the old
  engine, clears its output/resize callbacks, and uses generation plus engine
  identity to reject stale output, completion, and resize work.
- `StreamingTerminalView` treats a new engine identity as a new viewport:
  selection is cleared and the guarded initial resize is rearmed.
- TeleMux wraps touch drags rather than relying on xterm's default gesture
  behavior, because xterm's normal scrollback view can lose the drag arena to its
  text selection handler. `StreamingTerminalView` wraps `TerminalView` in a
  `GestureDetector(onVerticalDragUpdate:)` that jumps the scroll controller
  locally on the normal buffer, and in a `Listener(onPointerMove:)` that forwards
  drag deltas to the pane-targeted Live route on the alternate buffer.
  `simulateScroll` is disabled whenever that alternate-buffer callback is
  supplied, so xterm does not also synthesize its own scrolling.
- Live history is a copy-mode lifecycle, not wheel injection. TeleMux never
  synthesizes SGR wheel events; `TmuxLiveHistoryController` translates those
  forwarded drags into bounded `tmux copy-mode` and `send-keys -X scroll-up`
  exec commands, and cancels only the copy-mode it opened itself. See
  [Streaming Terminal](./feature-streaming-terminal.md).

## Update — 2026-07-11

Live pane focus is a tmux-wrapper policy, not an xterm rendering feature. The
xterm view continues to report its PTY viewport normally, while the tmux attach
uses `ignore-size` so that viewport cannot renegotiate the shared tmux window's
geometry or size-management mode.

## Related

- [Streaming Terminal](./feature-streaming-terminal.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [External Code Review](./workflow-external-code-review.md)
- [Dartssh2 Client Boundaries](./security-dartssh2-client-boundaries.md)
