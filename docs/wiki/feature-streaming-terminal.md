# Streaming Terminal

## Overview

TeleMux can open a **streaming** terminal over a real SSH PTY, rendered by the
`xterm` client-side emulator, instead of the timer-polled `tmux capture-pane`
snapshot model. It can stream either a plain SSH login shell or a PTY-backed
tmux attach for a selected pane, so a live cursor, the alternate screen
(vim/htop/less), scroll regions, colors, and true resize all work. The classic
Capture console remains available as the adaptive polling alternative.

## Where it lives

Interactive SSH capability (beside the existing exec capability):
- `lib/services/ssh/ssh_interactive_client.dart` — `SshInteractiveClient`
  (`openShell`/`openCommand`), `SshShellSession` (`output`/`write`/`resize`/`done`/
  `close`), `SshPtyConfig`, `SshInteractiveFailureKind`, `SshInteractiveException`
  (sanitized — carries only the enum kind).
- `lib/services/ssh/dartssh2_interactive_client.dart` — `DartSsh2InteractiveClient`
  wraps the same authenticated `SSHClient` via `client.shell(pty:)` /
  `client.execute(cmd, pty:)`; `.forTest(...)` injects a raw-opener seam.
- Exposed through the connection chain: `SshBackendConnection.interactiveClient`
  and `SshConnectionSession.interactiveClient` in
  `lib/services/ssh/ssh_connection_lifecycle.dart`;
  `ActiveConnectionState.interactiveClient` in
  `lib/providers/active_connection_provider.dart`;
  `activeInteractiveClientProvider` in
  `lib/providers/active_interactive_client_provider.dart`.

Terminal engine + rendering:
- `lib/services/terminal/guarded_streaming_terminal.dart` — `GuardedStreamingTerminal`,
  the hardened `xterm.Terminal` subclass every streaming open uses. TeleMux never
  instantiates a bare `Terminal`.
- `lib/services/terminal/terminal_stream_bridge.dart` — `TerminalStreamBridge`
  decodes `Uint8List` chunks to `String` across UTF-8 chunk boundaries (xterm's
  `Terminal.write` takes a `String`).
- `lib/services/terminal/terminal_key_binding.dart` — `parseTmuxKeyName(String)`
  maps the tmux key-name vocabulary (`C-c`, `S-C-M-Up`, `BTab`, `F1`..`F12`, …)
  to `ParsedTerminalKey(TerminalKey, ctrl/alt/shift)`.
- `lib/services/terminal/streaming_input_encoder.dart` — `StreamingInputEncoder`
  turns chrome input into `Terminal.keyInput`/`textInput`/`paste` calls.
- `lib/providers/streaming_terminal_provider.dart` — `streamingTerminalProvider`
  (`NotifierProvider<StreamingTerminalController, StreamingTerminalState>`) owns
  the current `SshShellSession`, current `xterm.Terminal`, and status; every open
  gets a fresh terminal; const `kStreamingMaxScrollbackLines = 2000`.
- `lib/providers/active_terminal_supervisor_provider.dart` — owns the
  pane-targeted Live route intent, foreground-service state, bounded recovery,
  secure resume hint lifecycle, and terminal cleanup. Standalone shells do not
  use this supervisor.
- `lib/services/tmux/tmux_live_history_controller.dart` — translates only
  pane-targeted Live alternate-buffer gestures into bounded, target-checked tmux
  copy-mode operations over the already authenticated exec capability.
- `lib/screens/terminal/streaming_console_screen.dart` — `StreamingConsoleScreen`
  (`StreamingConsoleOpenMode.plainShell` or `.tmuxAttach`), status/failure
  banners, lifecycle.
- `lib/widgets/terminal/streaming_terminal_view.dart` — thin wrapper over xterm's
  `TerminalView` (font scale → `TerminalStyle`, first-layout resize).

Entry point:
- `lib/screens/terminal/tmux_workspace_screen.dart` — an AppBar `IconButton`
  (`Icons.terminal`, tooltip "SSH shell"), enabled only when
  `activeInteractiveClientProvider` is non-null, pushes `StreamingConsoleScreen`.
  Pane-open actions route to the same screen in tmux-attach mode when Live is
  the loaded pane view setting.

## How it works

Output path:
```
profile -> SSH target resolution / host-key trust / auth -> authenticated SSHClient
        -> SshInteractiveClient.openShell(pty)  (new channel, NOT a new socket)
        -> SshShellSession.output (Uint8List) -> TerminalStreamBridge.decode
        -> Terminal.write(String) -> TerminalView (grid)
```
Input path:
```
keys bar / compose / quick commands / live IME field
        -> StreamingInputEncoder (sendLiteral/sendSpecialKey/sendPaste/sendEnter)
        -> Terminal.keyInput/textInput/paste -> Terminal.onOutput(String)
        -> session.write(utf8 bytes)  (PTY stdin)
```
Resize: `TerminalView(autoResize: true)` measures the viewport and calls
`Terminal.resize`, whose `onResize` callback funnels into
`StreamingTerminalController.resizeViewport`, debounced ~150 ms, then
`session.resize(cols, rows)` (SSH window-change → SIGWINCH). The screen also sends
one explicit resize after first layout so a redraw-on-resize program repaints even
at the 80×24 PTY default.

**Resize is device-originated only.** The engine is a `GuardedStreamingTerminal`
(see below), so `CSI 8 ; rows ; cols t` from the remote is dropped rather than
honoured: geometry flows viewport → PTY, never PTY → viewport. Note that the
device path above is what the guard exists to keep alive — `resizeViewport` is
driven from xterm's `onResize` during layout, outside the remote-origin window.

For a pane-targeted Live attach, `Fit Live window to screen` is enabled by
default. It is a Live-only setting: a fit-enabled attach waits for the first
positive viewport geometry and opens its PTY at that measured size. The setting
is sampled once for the new pane PTY, so changing it does not reconnect an
already attached pane. Standalone plain SSH shells do not wait for this
pane-specific measurement.

## The remote is untrusted: `GuardedStreamingTerminal`

Every open builds a `GuardedStreamingTerminal` rather than a bare
`xterm.Terminal`. A faithful VT emulator honours sequences a hostile host should
not get to use, and three were live defects: `CSI 8 t` (remote-chosen geometry +
an OOM process kill), `CSI Ps b` with a huge count (a ~34s UI-isolate ANR), and
a truncated `CSI 38 m` (a `RangeError` escaping `Terminal.write` before
`notifyListeners()`, freezing the view for the rest of the session). The guard
drops remote-originated resize, clamps repeat to one screen area, and contains
parser throws while recovering the repaint. It exposes counters, never logs.

The guard deliberately sits **after** parsing — the stream layer buffers only an
incomplete UTF-8 tail, so an escape sequence split across two network reads
defeats any text filter. Two limitations are accepted and test-pinned: a resize
raised from inside the notification is also dropped (harmless today — the
renderer resizes during layout, not during the notification), and containment
guarantees that rendering continues, **not** an atomic drop, so partial style
state can persist. Full rationale and the sequence table live in
[Xterm.dart Integration](./integration-xterm.md).

State model: the current mutable `Terminal` is held by the controller and passed
**by reference** to the view; Riverpod state (`StreamingTerminalState`) rebuilds
only on `status` changes, never per byte. A new open synchronously detaches the
old engine and creates a fresh one. A monotonic generation token plus terminal
identity drops any stale stream/resize/done event after a re-open, dispose, or
lifecycle close.

Tmux command wrappers have an additional serial lifecycle. A new command open
detaches its local PTY immediately, but normally waits for the preceding command
wrapper to finish remotely before it opens another command wrapper. This prevents
overlapping wrappers. When closing an interactive session, TeleMux requests
remote `TERM` before closing the SSH channel. If completion is still not observed
two seconds after that close request, only the local command-serialization gate
is released. This deadline prevents a permanently connecting UI; it does not
prove that the remote wrapper or its child died. Generation and owner guards make
late completion harmless. Plain SSH shells are not held behind that command-
wrapper gate.

## How to use it

- Connect a profile, reach the workspace screen, tap the "SSH shell"
  terminal icon in the AppBar (top-right). A login shell streams immediately.
- Open a pane while the Live pane view mode is selected to stream a tmux attach
  for that pane. `Focus live pane` and `Fit Live window to screen` are enabled
  by default and are sampled when this new Live PTY opens; neither alters an
  already attached pane. See [Tmux Live Attach](./feature-tmux-live-attach.md).
- Input goes through the existing chrome: the keys bar special keys, the live IME
  field, quick commands (text + CR when `sendEnterAfter`), and the compose sheet
  (multi-line paste, no auto-CR).

## Constraints and gotchas

- **Lifecycle / background:** a standalone plain SSH shell remains
  foreground-owned. Backgrounding closes it, and returning opens a fresh login
  shell with fresh in-memory scrollback. A pane-targeted Live route is different:
  the active-terminal supervisor keeps its existing PTY, terminal engine, and
  tmux lease during a real background transition only when Android has granted
  notification visibility and the foreground service is running. Without that
  visibility, Live is explicitly foreground-only and closes/restores on
  background rather than retaining hidden SSH traffic. `inactive` alone does
  not close either path. Explicit Back to Workspace, route replacement,
  disconnect, profile replacement, and task removal close the Live resources.
- **Foreground tmux exit:** leaving or replacing a pane-targeted Live route
  detaches input and rendering synchronously, requests remote `TERM`, then waits
  only a bounded UI time for normal wrapper cleanup. At two seconds the local
  command gate may be released for a later Live pane, but that local deadline is
  not evidence that a severed remote wrapper has terminated.
- **Bounded scrollback:** `kStreamingMaxScrollbackLines = 2000`, in memory only,
  never persisted.
- **Portrait width:** a readable font yields ~40–55 columns; many TUIs expect ≥80.
- **Errors are sanitized:** `SshInteractiveException`/`StreamingTerminalState`
  carry only a `SshInteractiveFailureKind` enum — never host, pane, command, or
  payload. UI copy is generic ("Terminal stream unavailable" / "Terminal
  disconnected").
- **Clipboard/OSC safety:** `Terminal.onPrivateOSC` is left null, so remote OSC 52
  (clipboard) and OSC 8 (hyperlink) are inert. See [Xterm.dart Integration](./integration-xterm.md).
- The classic `capture-pane` console still exists; it is a separate render path
  selected by Capture mode.

## Update — 2026-07-12: continuity, recovery, and history ownership

Pane-targeted Live now has a single owner above the streaming controller. It
starts the Android foreground service while the Activity is visible, keeps the
same healthy PTY/xterm objects while the app is backgrounded, and exposes only
generic state to the route. A real stream interruption first tries a replacement
PTY on the current authenticated SSH session. If that fails, the active
connection boundary rebuilds the same saved profile through SSH-target
validation, host-key trust, and credential handling before a fresh attach.
Retries are generation-owned and bounded; exhaustion leaves a generic
`Reconnect` action instead of transport details.

Touch history intentionally remains split by source:

- Capture retains its existing local captured-history and follow/paused scroll;
  its jump control also rechecks the actual scroll metrics when a user drag or
  fling settles, so it disappears after reaching the tail without treating
  programmatic bottom jumps as user navigation.
- A normal-buffer plain SSH shell uses the local xterm scroll controller.
- A pane-targeted Live alternate buffer sends coalesced, bounded vertical
  operations to its canonical tmux pane. A downward finger gesture opens older
  history and an upward gesture returns toward the tail. TeleMux enters
  copy-mode only when the pane was not already in it. While its own copy-mode is
  away from tail, a bottom-right jump control serially cancels that owned mode;
existing user copy-mode is never claimed. Failures show generic feedback and
never close the Live PTY.

When recovery retains the same authenticated SSH exec client, history ownership
also remains with that Live route across the supervisor generation. A rebuilt
SSH client is a conservative ownership boundary: the prior controller cannot
cancel copy-mode after retirement, and copy-mode observed by the new client is
treated as user-owned.

The special-key row is ordered `MODE`, `C-b`, `ESC`, `TAB`, `CTRL`, `ALT`, `⌫`,
`\n`, `RET`. `MODE` sends the fixed `BTab` chord (Shift+Tab) that cycles Claude
Code modes. The single fixed newline chord `\n` bypasses sticky modifiers; plain
`RET` still uses the current sticky modifier state.

## Update — 2026-07-13: Ctrl+Enter and root-unlock boundary

`C-RET` is not sent through a separate SSH exec command. The streaming input
encoder writes the CSI-u sequence `ESC[13;5u` to the same PTY as ordinary
terminal input. A pane-targeted Live attach temporarily acquires the tmux
server's guarded extended-key lease before it starts, so tmux receives that
modified Return sequence distinctly. The lease and its cleanup are described in
[Tmux Live Attach](./feature-tmux-live-attach.md).

The application root biometric gate is mandatory at cold start and after a true
hidden/paused return. It is not a per-pane prompt. While that root gate is
locked or a biometric prompt is pending, a plain shell and foreground-only Live
route defer reopening, recovery, and remote resize work; a successful root
unlock releases the deferred work once. Cancellation, unavailable enrollment,
lockout, and platform failure leave terminal recovery closed and expose only
generic UI state.

## Update — 2026-07-14: the newline key sends meta-return, not CSI-u

The two former Return chords collapsed into one fixed newline key, labelled
`\n`, which emits meta-return (`ESC` + `CR`, i.e. Alt/Option+Enter) instead of
the CSI-u `ESC[13;5u` described in the 2026-07-13 note. Current
Claude Code (v2.1.208) silently drops `ESC[13;5u` — verified end-to-end through
tmux — so that chord never inserted a newline. Meta-return is what such TUIs
treat as an in-field soft newline; it reaches the pane verbatim even under
`extended-keys always`, and unlike a bare LF it never submits at a plain shell
prompt. The extended-key lease in [Tmux Live Attach](./feature-tmux-live-attach.md)
is no longer required for this chord and is now vestigial for it.

## Update — 2026-07-10

- Streaming now has two explicit open modes: a standalone plain shell and a
  pane-targeted tmux attach.
- Terminal engines are session-scoped. Synchronous detach clears callbacks,
  resize state, the UTF-8 bridge, and the old engine reference before teardown
  awaits subscription cancellation or SSH close.
- Tmux target validation and engine-save routing are documented in
  [Tmux Live Attach](./feature-tmux-live-attach.md).

## Update — 2026-07-11

- Foreground Live navigation has bounded UI waiting while tmux command wrappers
  normally serialize until remote completion, with a two-second local escape
  hatch after a close request.
- The Live focus and fit preferences are persisted as non-secret terminal
  settings and are applied only when a new pane-targeted Live PTY opens. Fit is
  enabled by default.

## Related

- [Xterm.dart Integration](./integration-xterm.md)
- [Terminal ANSI Rendering](./feature-terminal-ansi-rendering.md) — the classic SGR/capture render path
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Tmux Workspace UI](./feature-tmux-workspace-ui.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
