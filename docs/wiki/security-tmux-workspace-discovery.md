# Tmux Workspace Discovery

## Overview

TeleMux discovers tmux sessions, windows, panes, and captured pane content through a typed workspace service. The service is the approved boundary for parsing tmux stdout into workspace models while keeping command failures, SSH errors, and parser failures sanitized.

## Where it lives

- `lib/services/ssh/ssh_exec_client.dart:6` defines `SshExecClient.executeForOutput`.
- `lib/services/ssh/ssh_exec_client.dart:39` defines `SshExecOutput`.
- `lib/services/ssh/dartssh2_exec_client.dart:22` implements output execution for `dartssh2`.
- `lib/services/tmux/tmux_workspace_service.dart:7` defines `TmuxWorkspaceFailureKind`.
- `lib/services/tmux/tmux_workspace_service.dart:14` defines sanitized `TmuxWorkspaceFailure`.
- `lib/services/tmux/tmux_workspace_service.dart:102` defines `TmuxWorkspaceService`.
- `test/services/tmux/tmux_workspace_service_test.dart:6` covers the fake-tested service behavior.

## How it works

`TmuxWorkspaceService.discoverWorkspace()` runs `TmuxCommands.listAllPanes()` through `SshExecClient.executeForOutput`, then parses successful stdout with `TmuxParser.parseFullTree()`.

`TmuxWorkspaceService.capturePane(paneId)` validates the pane target, runs `TmuxCommands.capturePane(paneId)`, then parses successful stdout with `TmuxParser.parsePaneContent()`.

The result shapes are typed:

- `TmuxWorkspaceDiscoverySuccess` returns parsed `TmuxSession` values and stdout/stderr byte counts.
- `TmuxWorkspaceDiscoveryFailure` wraps `TmuxWorkspaceFailure`.
- `TmuxPaneCaptureSuccess` returns `TmuxPaneContent` and stdout/stderr byte counts.
- `TmuxPaneCaptureFailure` wraps `TmuxWorkspaceFailure`.

The `dartssh2` adapter has two execution modes:

1. `execute()` returns a channel for stdin-oriented operations such as tmux paste and keeps stdout/stderr as byte counts.
2. `executeForOutput()` collects bounded stdout/stderr text for discovery and capture parsing.

## How to use it

Pass the authenticated `SshConnectionSession.execClient` into the service only after SSH target resolution, host-key trust, and authentication have succeeded:

```dart
final service = TmuxWorkspaceService(client: session.execClient);
final result = await service.discoverWorkspace();
```

Handle failures through the typed result instead of displaying raw exception text:

```dart
if (result case TmuxWorkspaceDiscoveryFailure(:final failure)) {
  // Show a generic workspace refresh error; do not include tmux output.
  failure.toString();
}
```

## Constraints and gotchas

- Do not call `executeForOutput` before `SshConnectionLifecycle` has enforced SSH target resolution, mandatory host-key trust, and authentication.
- Do not use the output path for sensitive stdin paste payloads. Paste execution remains on the stdin-oriented `TmuxPasteSshExecutor` path.
- Do not route terminal literal text through `TmuxKeySender`; key sending is limited to non-sensitive `TmuxKeyChord` names, while literal text belongs to the stdin-oriented `TmuxPasteSshExecutor` path.
- `TmuxWorkspaceFailure.toString()` must stay sanitized. It includes only the failure kind and optional exit code, not command strings, pane IDs, stdout, stderr, pane content, paths, hostnames, or tmux target metadata.
- Successful pane capture intentionally returns terminal content through `TmuxPaneContent`; callers must treat it as sensitive and avoid logs, reports, persistence, or crash diagnostics.
- `executeForOutput` enforces timeout around exec session open plus stdout/stderr completion, and bounded stdout/stderr collection. Output-limit failures are mapped to sanitized workspace failures by the service.
- Tests use fakes. End-to-end SSH/tmux runtime verification is still separate evidence.

## Related

- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Tmux Paste SSH Executor](./security-tmux-paste-ssh-executor.md)
- [Tmux Stdin Paste Requests](./security-tmux-stdin-paste-requests.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
