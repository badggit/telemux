# Tmux Live Attach

## Overview

TeleMux can open a selected tmux pane as a live SSH PTY instead of repeatedly
capturing snapshots. The live route attaches to the pane's session and renders
the tmux client through a fresh xterm engine. With the default `Focus live pane`
setting, it temporarily zooms the selected pane in that shared tmux window;
with focus disabled, it leaves the complete tmux layout visible. The alternative
Capture mode remains available for adaptive, read-and-send polling.

`Fit Live window to screen` is a second Live-only setting and is enabled by
default. Fit uses the phone's measured terminal grid for the next pane-targeted
Live PTY, temporarily changes the shared tmux window so that grid governs its
size, and restores the former state when the wrapper exits. With fit disabled,
the attach preserves the historical `ignore-size` behavior and does not change
the shared size policy or geometry.

Tmux zoom and fit geometry are window-scoped shared state. Both controls assume
the agreed single-TeleMux-client workflow, not client-local pane isolation:
another tmux client can observe the temporary selection, zoom, size, or policy.

The attach path is local to the authenticated SSH connection. It does not
require a server agent, daemon, relay, or coordination service.

## Where it lives

- `lib/services/tmux/tmux_commands.dart` — `TmuxCommands.attachPane` builds the
  fail-fast full-layout or focused attach wrapper.
- `lib/screens/terminal/pane_console_launch_target.dart` — carries canonical
  session and pane ids plus display-only metadata between routes.
- `lib/screens/terminal/pane_console_launcher.dart` — maps the selected pane
  view mode to Capture or Live.
- `lib/screens/terminal/tmux_workspace_screen.dart` — gates pane opening on a
  fully loaded terminal setting.
- `lib/screens/terminal/streaming_console_screen.dart` — opens either a plain
  SSH shell or a tmux attach command and owns the live-pane chrome.
- `lib/providers/streaming_terminal_provider.dart` — owns the current SSH PTY
  session and creates a fresh xterm engine for every open.
- `lib/providers/active_terminal_supervisor_provider.dart` — owns the
  pane-targeted Live lifecycle, foreground-service handoff, secure resume hint,
  recovery generation, and explicit cleanup boundary.
- `lib/services/tmux/tmux_live_history_controller.dart` — owns bounded,
  canonical-pane copy-mode history actions for an active Live route.
- `lib/screens/settings/terminal_settings_screen.dart` — persists the pane view
  mode and the Live-only `Focus live pane` and `Fit Live window to screen`
  choices, and locks navigation around non-cancellable writes.

## Stable targeting and fail-fast attach

Pane launch targets carry canonical tmux ids:

- session id: `$` followed by decimal digits, such as `$0`;
- pane id: `%` followed by decimal digits, such as `%3`.

`TmuxCommands.attachPane` rejects non-canonical ids before building a shell
command. It does not attach by mutable session name or by whichever pane happens
to be active.

Both remote wrapper shapes perform the attach in this order:

1. Resolve and validate the target pane's current `window_id`.
2. Confirm that the pane still belongs to the expected session and window.
3. Select the window by pane id.
4. Run `select-pane -Z` for the pane.
5. Revalidate the target and attach by stable session id only in the successful
   final branch.

The identity check deliberately fails the queue if the pane disappeared, moved
to a different session, or moved to a different window after the window id was
captured, including after mutable focused setup. `attach-session` therefore
cannot fall through to an unrelated active pane.

`select-pane -Z` does not create zoom on an unzoomed window. Its role here is to
select the pane without clearing zoom that already exists.

Focused and Full-layout wrappers install the same opaque per-window owner before
mutable setup. A newer Live wrapper replaces that owner, making earlier cleanup
a no-op. Full-layout never creates zoom, but it still uses the shared owner and
cleanup to restore only the state it changed. It selects the validated target
pane before attach, so it is not a general no-mutation tmux operation. A
pre-existing user zoom is preserved.

## Shared restoration, focused zoom, and geometry

Before either Live wrapper mutates tmux, it snapshots stable session/window/pane
identities, the session's selected window, active pane, zoom state, window
dimensions, pane membership, and whether `window-size` is locally overridden or
inherited. A fit-enabled wrapper also snapshots the exact `window_layout`. It
installs the common opaque window owner and `EXIT`/signal cleanup before setup.
Focused mode alone runs `resize-pane -Z` when it needs to create a removable
zoom; if the window was already zoomed, it borrows that user zoom and does not
claim the right to remove it.

When fit is enabled, the wrapper temporarily sets `window-size` to `latest`,
attaches without `ignore-size`, and lets the measured phone PTY size the shared
window. On owned exit it restores the saved dimensions, replays the exact pane
layout, and then restores the former local-or-inherited `window-size` policy.
Layout replay is guarded by the same owner and pane-membership checks. When fit
is disabled, the wrapper attaches with `ignore-size`, does not snapshot or replay
the layout, does not set `window-size`, and does not resize the window.

On wrapper exit, restoration runs only while the common owner still matches and
the saved pane membership remains safe. An app-owned zoom is removed; a
pre-existing zoom remains enabled and the prior active pane is restored only
when its stable identity remains safe. The original session window is restored
under the same identity checks. If a pane was deleted or moved, TeleMux skips the
affected target mutation rather than applying a stale snapshot.

Each wrapper runs `tmux attach-session` as a tracked child and waits for it. Its
`HUP`, `INT`, and `TERM` traps first terminate and reap that child, then use the
same idempotent restoration path as `EXIT`. The SSH adapter asks the remote PTY
for `TERM` before closing its channel, allowing those traps to run when the
transport remains healthy.

The streaming controller normally serializes tmux command wrappers until remote
completion. Two seconds after a close request, it can release only its local
command gate so that a later Live pane is not stuck connecting. This is not a
claim that the remote wrapper or its tracked child has terminated; owner and
generation guards make a late cleanup harmless.

The attach queue is validated against tmux 3.4 and does not use `wait-for`.

## Server-wide extended-key lease

The `extended-keys` tmux option is server-wide rather than pane-local. Before a
Live attach starts, its wrapper atomically claims an opaque server owner token.
The first current owner snapshots the prior `extended-keys` value and switches
the server to `always`; a later current owner takes ownership without replacing
that original snapshot. The wrapper confirms its owner token before attaching.

Cleanup runs before the window-owner and pane-membership guards, because the
extended-key option has a different scope. It restores the saved value and
removes the server markers only when its token is still current. A superseded
wrapper therefore cannot undo a newer attach's forwarding. HUP, INT, TERM, and
normal wrapper exit take the same guarded cleanup path. The lease does not create
a second SSH exec path or persist a tmux server setting after the final owner
releases it.

The lease is now vestigial. It existed so tmux would forward the CSI-u
`ESC[13;5u` Ctrl+Enter sequence distinctly, but TeleMux no longer sends CSI-u:
the newline key emits meta-return (`ESC` + `CR`), which reaches the pane verbatim
regardless of `extended-keys`. Nothing outside `TmuxCommands` and its test reads
the option today, so the lease claims and restores `extended-keys always` without
any current consumer. It is retained because it is guarded, self-restoring, and
safe to leave in place — not because a shipped chord depends on it. See
[Streaming Terminal](./feature-streaming-terminal.md).

## Terminal lifecycle

Every plain-shell or tmux-attach open gets a new `xterm.Terminal`. Before the
first asynchronous wait of a new open, `StreamingTerminalController` detaches
the previous session synchronously:

- bump the generation token;
- clear the current session, subscription, terminal, and resize timer fields;
- cancel the resize timer;
- reset the chunked UTF-8 bridge;
- set the old terminal's `onOutput` and `onResize` callbacks to null.

Subscription cancellation and SSH session close then run independently and
swallow teardown errors. A slow old close cannot keep the new target attached to
the old terminal. Output, resize, open completion, and session completion all
require both the current generation and the current terminal identity before
they mutate state.

Pane-targeted foreground navigation uses a bounded UI wait for normal remote
wrapper completion before its route pops or changes to Capture. It never holds
the route forever after transport loss. Two seconds after close was requested,
the local command gate may release a later wrapper; this does not prove the old
remote process is gone.

When `StreamingTerminalView` receives a different terminal identity, it clears
selection and rearms the one-shot initial viewport resize. The post-frame resize
also checks widget mount, view generation, and terminal identity before sending
geometry to the current PTY.

This replacement boundary prevents alternate-screen, mouse, bracketed-paste,
cursor-mode, and scrollback state from one tmux client leaking into a later
plain SSH shell or another attach.

## Live-pane scrolling

The Live attach uses tmux's alternate screen, so xterm's normal-buffer
scrollback is not the pane history. A vertical alternate-buffer gesture is
therefore handled by `TmuxLiveHistoryController`, which uses the existing
authenticated `SshExecClient` to address the route's canonical pane id. It does
not enable tmux's global `mouse` option and does not require or alter the user's
tmux prefix key.

The controller first queries whether the target pane is already in copy-mode. If
not, a downward finger gesture enters copy-mode and performs a bounded
scroll-up; an upward gesture moves toward the live tail. It coalesces rapid
pointer deltas and limits every operation, so a long swipe cannot produce an
unbounded exec queue. While TeleMux owns an away-from-tail copy-mode, the
terminal shows a bottom-right jump control. It serializes with touch commands
and cancels exactly that owned copy-mode to return to the live tail. If the user
had already entered copy-mode, TeleMux can scroll it but never shows the control
or cancels that user-owned mode.

A supervisor generation change keeps that ownership only when the selected
profile and authenticated exec client are unchanged. This preserves a
TeleMux-owned copy-mode through a same-connection PTY replacement. A different
exec client retires the old controller without a stale cancel; if the target is
already in copy-mode on that new connection, it is conservatively treated as
user-owned and has no tail control.

Each command rechecks the stable session, pane, and copy-mode state. A route or
connection generation change makes late work harmless. A command failure shows
only generic history feedback and leaves PTY input/output and the Live recovery
state intact.

## Settings and route ownership

The workspace enables pane-open actions only when `terminalSettingsProvider`
has settled `AsyncData<TerminalSettings>` with neither loading nor error state.
This also rejects stale values carried during a refresh. Pane preview and the
plain SSH shell remain available because neither depends on the pane view mode.

Terminal Settings is the sole selector for the persisted Capture or Live engine.
It awaits `saveEngine`, reports only generic storage failures, and keeps its own
controls and `PopScope` guarded while the non-cancellable write is pending. An
open console does not change engine directly. After Terminal Settings returns,
the relevant pane applies the saved engine when it is reopened; its opaque
profile reference and canonical pane target remain unchanged.

Terminal Settings uses one `_saving` guard for all controls. Its `PopScope` and
segmented controls remain locked until the real storage future succeeds or
fails. There is no UI timeout: timing out a non-cancellable preferences write
would report a false failure while allowing the late write to change state.

`Focus live pane` and `Fit Live window to screen` are non-secret persisted
booleans, enabled by default when their values are missing, malformed, or
unavailable. The controls are shown only while Live is selected; choosing Capture
hides them without clearing saved values. Each new Live open snapshots both
values. Changing either one never changes an already attached pane.

## Constraints and gotchas

- Focused Live temporarily changes shared tmux selection and, only from an
  unzoomed starting state, shared window zoom. Fit-enabled Live temporarily
  changes the shared size policy, geometry, and pane layout. Use both controls
  with the agreed single-TeleMux-client workflow; neither is client-local
  isolation.
- Full-layout Live never creates zoom, but it shares the owner, tracked-child
  traps, and guarded cleanup with Focused Live.
- Pane-targeted Live alternate-buffer drag is a targeted copy-mode history
  control, not a tmux mouse report. Normal-buffer scrolling remains local to
  xterm, and Capture keeps its separate local captured-history behavior.
- Terminal content and scrollback stay in memory. Do not log or persist PTY
  output, input, tmux metadata, or generated attach commands.
- A standalone plain SSH shell has no pane target and therefore no pane-engine
  selection or focus behavior.

## Verification

The attach and lifecycle tests cover:

- attach command construction for canonical id validation and fail-fast queue
  ordering;
- common owner/trap construction, guarded app-owned zoom removal, and
  preservation of pre-existing zoom;
- Full-layout attach without creating zoom, but with guarded common cleanup;
- final target validation, owned local-or-inherited `window-size` restoration,
  fit-enabled geometry and exact-layout restoration, and fit-disabled
  `ignore-size` preservation;
- terminal replacement, stale callback rejection, and resize identity guards;
- settings readiness, default focus persistence, awaited saves, route-current
  races, bounded navigation close, command-wrapper serialization, unmount,
  storage failures, and saves delayed beyond five seconds.
- atomic server-lease claim, owner handoff, first-snapshot preservation, guarded
  restoration, and isolated tmux socket cleanup.

## Update — 2026-07-12: supervised continuity

Only pane-targeted Live is eligible for Android foreground continuity. While
notification visibility is granted, the supervisor starts a visible foreground
service before a real background transition and preserves the healthy SSH
transport, PTY, xterm engine, and Live wrapper lease. The lock overlay does not
dispose those objects. The persistent notification is intentionally generic and
contains neither connection nor terminal data.

If the service cannot be started, the route remains usable while foregrounded
but is marked foreground-only; backgrounding then closes it through the normal
guarded wrapper cleanup. Task removal, Back to Workspace, a Settings-driven
Capture selection, disconnect, and profile replacement all perform the same
idempotent release path. A real stream failure recovers by trying a new PTY first and the
full trusted SSH lifecycle second. A host-key approval requirement, rejected
target, missing profile/pane, or exhausted retry budget never silently attaches
to another pane and is surfaced only as generic retryable UI.

## Related

- [Streaming Terminal](./feature-streaming-terminal.md)
- [Tmux Workspace UI](./feature-tmux-workspace-ui.md)
- [Xterm.dart Integration](./integration-xterm.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
