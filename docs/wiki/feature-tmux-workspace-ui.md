# Tmux Workspace UI

## Overview

TeleMux splits connected tmux usage into two UI surfaces:

- workspace overview: browse sessions, windows, and panes, show a read-only pane
  preview, and open a dedicated console route;
- pane console: show one pane full screen through either adaptive Capture or a
  live tmux attach, and send terminal input through the selected input mode.

The overview is intentionally preview-only. It does not render terminal input
controls, special-key controls, manual paste dialogs, or text fields while the
pane tree is visible.

## Where it lives

- `lib/providers/tmux_workspace_provider.dart` owns workspace discovery,
  selection, and 100-line pane preview capture.
- `lib/providers/tmux_pane_terminal_provider.dart` owns one-pane console state,
  1000-line capture, input sending, special-key sending, and post-input
  recapture lifecycle guards.
- `lib/providers/capture_viewport_provider.dart` owns the serial Capture
  viewport lease that fits a selected pane to the measured console grid before
  capture polling begins.
- `lib/providers/active_terminal_supervisor_provider.dart` owns a
  pane-targeted Live route after it is opened; the workspace remains a
  preview-only navigation surface.
- `lib/providers/terminal_settings_provider.dart` exposes the non-secret
  terminal input mode, pane view mode, Live focus and fit choices, capture,
  refresh, and font settings.
- `lib/screens/terminal/tmux_workspace_screen.dart` renders the overview and
  opens pane consoles.
- `lib/screens/terminal/pane_console_screen.dart` renders the full-screen pane
  Capture console.
- `lib/screens/terminal/streaming_console_screen.dart` renders the live tmux
  attach and the standalone plain SSH shell.
- `lib/screens/settings/terminal_settings_screen.dart` lets the user choose the
  pane view mode, Live-only focus and fit behavior, Capture behavior, and
  terminal font size.
- `lib/widgets/tmux/session_tree.dart` renders the session/window/pane tree.
- `lib/widgets/terminal/pane_capture_view.dart` renders the read-only preview.
- `lib/widgets/terminal/pane_terminal_view.dart` renders the full console
  content.
- `lib/widgets/terminal/terminal_console_keys_bar.dart` renders reusable console
  input, special keys, and the Direct/Protected input toggle.

## Workspace Overview

`tmuxWorkspaceExecClientProvider` watches `activeConnectionProvider`. It returns
the active session's `SshExecClient` only when `ActiveConnectionState` has a
usable authenticated session; otherwise it returns `null`.

With no usable `SshExecClient`, `TmuxWorkspaceController` stays disconnected and
refresh/capture actions do not execute tmux commands. With an authenticated exec
client, `refreshWorkspace()` builds a `TmuxWorkspaceService`, runs workspace
discovery, and stores parsed `TmuxSession` values in memory.

Selection follows deterministic defaults:

- keep the previous session/window/pane when those ids still exist after refresh;
- otherwise select the attached session, active window, and active pane;
- fall back to the first available session/window/pane when no active marker is
  present.

`captureSelectedPane()` runs only for the selected pane and stores the returned
`TmuxPaneContent` in memory. The overview capture path uses the preview budget:
100 parsed lines and a smaller stdout byte cap. The preview scroll position is
biased to the bottom so the newest pane output is visible.

Pane rows have two separate actions:

- tapping the row selects the pane and captures the read-only preview;
- tapping the open-console button opens `PaneConsoleScreen` for Capture or
  `StreamingConsoleScreen` for Live.

The open-console action is disabled until `terminalSettingsProvider` has settled
`AsyncData` with neither loading nor error state. This includes refresh states
that still carry a stale value. Pane preview and the standalone plain SSH shell
do not depend on this setting and remain independent.

The default console opener carries stable raw session and pane ids as command
targets. Session name remains display-only. Visible labels are display-safe:
session name, window index/name, and `Pane N`. The UI does not display pane ids,
current paths, current commands, pane titles, stdout, stderr, or command strings
as labels.

The persisted pane engine is loaded before a Workspace pane can open. Workspace
uses that last saved Capture or Live choice instead of assuming Live. Terminal
Settings is the only place that changes the engine choice. A Capture console has
no direct bolt control that changes it. After Settings saves Capture to Live,
reopening the relevant pane carries the same opaque profile reference and
canonical pane target, so Live opens the selected connection rather than an
unbound terminal.

## Pane Console

Dedicated terminal routes are the only production screens that send terminal
input. They include the Capture and Live pane consoles and the standalone plain
SSH shell. In Capture mode `PaneConsoleScreen` opens a
`TmuxPaneTerminalTarget`, captures up to 1000 lines within the console byte
budget, and shows the terminal surface as the dominant full-screen content. In
Live mode `StreamingConsoleScreen` attaches a real SSH PTY to the selected tmux
pane; the same screen opens the standalone shell without a pane target. The
loaded `Focus live pane` value is sampled for each new Live PTY: its default
focused behavior temporarily uses shared tmux zoom, while disabled focus keeps
the complete layout visible. `Fit Live window to screen` is also Live-only and
enabled by default. A fit-enabled pane attach waits for its first measured phone
grid, temporarily resizes the shared tmux window, and restores the former
dimensions, pane layout, and size policy when it exits. Disabling fit retains
`ignore-size`, so no shared size policy, geometry, or layout changes. Neither fit
nor focus is client-local isolation.
The workspace tree and pane list are not rendered on these routes.

`TmuxPaneTerminalController` keeps separate lifecycle generations for target,
capture, and input operations. Stale capture/input results are ignored after
target switches, disconnects, active-client changes, or provider disposal. A
successful text or special-key send triggers a recapture of the same pane.

Console failures are represented as typed sanitized state. UI copy remains
generic, such as `Terminal output unavailable`, `Text was not sent`, or
`Special key was not sent`.

## Input Modes

Terminal input mode is a non-secret setting persisted through
`SharedPreferencesAsync` and toggled from the console keys bar:

- Direct key input is the default and uses the tmux key-oriented path. Ordinary
  committed text is sent from the inline input field without a popup, hardware
  printable key events can send text, and special keys use named tmux key chords.
- Protected paste/input sends ordinary text through the reviewed stdin/buffer
  request path. It keeps ordinary text out of tmux command strings and is the
  safer choice for sensitive input.

The console input area always shows the active mode and concise safety copy.
Direct mode queues committed text locally and drains it serially so quick input
does not start overlapping sends. Active IME composition is not sent until the
text is committed. The queue is cleared on widget disposal so pending route
teardown does not send queued text afterward.

Only the enum value is persisted. Terminal output, typed text, pane metadata,
connection metadata, credentials, and paste buffers are not stored by this
feature.

## Verification

Relevant tests cover:

- overview refresh, selection, preview capture, stale async guards, and generic
  preview failures;
- absence of overview input controls and overview input provider endpoints;
- display-safe session tree labels;
- settings-gated navigation from overview to the selected Capture or Live
  console;
- console capture budget, Direct input, Protected stdin-only input, special key
  sends, sanitized failures, post-input recapture, and disposal guards;
- settings load/save behavior and generic settings failure UI;
- terminal input direct auto-send, IME composition guard, FIFO serialization,
  hardware printable key handling, protected Send-only behavior, and disabled
  states.

Static boundary checks should keep returning no production hits for overview
input widgets/callbacks and Protected payload-in-command helpers.

## Constraints and Gotchas

- Do not inject an exec client until `SshConnectionLifecycle` has completed SSH
  target resolution, host-key trust, and authentication.
- Pane preview and console content are sensitive. They may be displayed to the
  user, but must not be logged, persisted, written to reports, or included in
  exceptions.
- Workspace overview must stay preview-only. Do not re-add text input, manual
  paste, special-key controls, or hidden input callbacks there.
- Protected input must remain stdin-only for ordinary text. It must not use
  command-string payloads, base64 payload helpers, or the legacy
  `loadBufferAndPaste` path.
- Direct input is intentionally less private because ordinary text goes through
  the key-oriented tmux command path. Keep this visible where the user types.
- Async workspace and console operations must confirm the captured operation
  identity before mutating state after `await`.

## Update — 2026-07-10

Pane routing now treats the loaded view mode as a prerequisite rather than
falling back while settings load. Terminal Settings is the sole Capture/Live
engine selector: it awaits the preferences write and reports generic storage
failure. An open console does not change engine directly. Returning from
Terminal Settings applies the saved choice when the relevant pane is reopened,
while its opaque profile reference and canonical pane target remain unchanged.

Terminal Settings disables all controls and blocks `PopScope` while a storage
write is pending. The guard waits for the real non-cancellable write to succeed
or fail and has no time-based completion path.

## Update — 2026-07-11

`Focus live pane` is a non-secret setting, enabled by default and shown only when
Live is selected. Capture hides the control without clearing its stored value;
the value applies only when the next Live PTY opens.

`Fit Live window to screen` is a non-secret setting, enabled by default and also
shown only when Live is selected. Capture hides it without clearing the saved
value. It applies to the next pane-targeted Live PTY, never to an already
attached pane or to a standalone SSH shell.

Leaving a pane-targeted Live route or applying a Settings-driven Capture choice
first blocks repeated input/navigation, requests remote `TERM`, and gives normal cleanup a
bounded chance to finish. Two seconds after the close request, the local command
gate can release a later Live wrapper so it does not remain connecting. This
deadline does not prove that a remote wrapper terminated. Full and Focused Live
wrappers use one shared owner, so late cleanup from an older wrapper cannot
restore over a newer one.

Stable tmux targeting and PTY replacement are documented in
[Tmux Live Attach](./feature-tmux-live-attach.md).

## Update — 2026-07-12: viewport, continuity, and app lock

Capture now measures the visible terminal area after its chrome, keyboard, and
safe-area constraints. It acquires a guarded remote viewport lease before the
first capture: the lease selects and, when necessary, temporarily zooms the
canonical pane, applies the measured grid, and snapshots the prior shared tmux
state. Lease acquisition is serialized. A successor waits for the prior remote
cleanup acknowledgement before it takes a snapshot, so it cannot restore a
phone-sized intermediate layout as if it were user state. Stale measurements,
route changes, and invalid grids are discarded.

Capture polling and its accepted local follow/paused scroll semantics remain
unchanged once the lease is active. A true background transition stops polling
and releases the lease; a foreground return waits for a new measurement and a
new lease. Capture never uses the foreground service or retains phone-specific
tmux geometry while invisible.

The root privacy gate now covers the workspace and every console route. Content
cannot receive pointer, focus, keyboard, or accessibility interaction until the
mandatory biometric prompt unlocks it. The lock is required on cold start and
after a true hidden/paused return; there is no pane-specific prompt or runtime
opt-out. A locked process with an unfinished Live descriptor presents a generic
Resume offer only after unlock; the user must confirm before profile lookup, SSH
activity, or Live navigation. The offer can be declined and is then cleared. An
already supervised healthy Live session is revealed after unlock instead of
being recreated. Pending root authentication also defers foreground-only
terminal recovery and reopening.

The first keys row keeps the fixed order `MODE`, `C-b`, `ESC`, `TAB`, `CTRL`,
`ALT`, `⌫`, `\n`, `RET`. The leading `MODE` key sends the fixed `BTab` chord
(Shift+Tab), which cycles Claude Code modes. The single `\n` newline key sits
directly beside `RET`, not on the other side of Backspace.

## Related

- [Tmux Workspace Discovery](./security-tmux-workspace-discovery.md)
- [Tmux Stdin Paste Requests](./security-tmux-stdin-paste-requests.md)
- [Tmux Paste SSH Executor](./security-tmux-paste-ssh-executor.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Connection Profiles](./feature-connection-profiles.md)
