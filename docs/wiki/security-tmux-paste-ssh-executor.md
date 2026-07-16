# Tmux Paste SSH Executor

## Overview

TeleMux has an SSH paste executor layer for running `TmuxPasteRequest` without embedding pasted text in command strings. The layer defines a small SSH exec port, a minimal `dartssh2` exec adapter, a tmux-specific executor, sanitized result and exception types, and timeout/cancel behavior that protects the caller from hung paste waits.

## Where it lives

- `lib/services/ssh/ssh_exec_client.dart:3` defines `SshExecClient`.
- `lib/services/ssh/ssh_exec_client.dart:14` defines `SshExecChannel`.
- `lib/services/ssh/ssh_exec_client.dart:24` defines `SshExecResult`.
- `lib/services/ssh/ssh_exec_client.dart:39` defines `SshExecOutput`.
- `lib/services/ssh/ssh_exec_client.dart:63` defines `SshExecOutputLimitException`.
- `lib/services/ssh/dartssh2_exec_client.dart:9` defines `DartSsh2ExecClient`.
- `lib/services/ssh/dartssh2_exec_client.dart:114` adapts `SSHSession` to `SshExecChannel`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:134` exposes an authenticated session `execClient`.
- `lib/services/tmux/tmux_paste_ssh_executor.dart:8` defines `TmuxInputOperationGuard`.
- `lib/services/tmux/tmux_paste_ssh_executor.dart:12` defines `TmuxInputOperationCancelled`.
- `lib/services/tmux/tmux_paste_ssh_executor.dart:16` defines `TmuxPasteFailureKind`.
- `lib/services/tmux/tmux_paste_ssh_executor.dart:25` defines `TmuxPasteExecutionResult`.
- `lib/services/tmux/tmux_paste_ssh_executor.dart:45` defines `TmuxPasteExecutionException`.
- `lib/services/tmux/tmux_paste_ssh_executor.dart:62` defines `TmuxPasteSshExecutor`.
- `test/services/tmux/tmux_paste_ssh_executor_test.dart:11` covers the success flow and command payload exclusion.
- `test/services/tmux/tmux_paste_ssh_executor_test.dart:231` covers the executor-boundary timeout for a never-completing wait future.

## How it works

`SshExecClient` is the dependency boundary for one SSH exec command. It does not create sockets by itself; callers must provide an implementation that already sits behind SSH target resolution and host-key verification.

The port shape is:

```dart
abstract interface class SshExecClient {
  Future<SshExecChannel> execute(String command);

  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  });
}

abstract interface class SshExecChannel {
  Future<void> writeStdin(List<int> bytes);
  Future<void> closeStdin();
  Future<SshExecResult> wait({required Duration timeout});
  Future<void> cancel();
}
```

The port has two command shapes, and the paste path uses only the first:

- `execute(command)` returns a streaming `SshExecChannel`. Its `SshExecResult` carries `exitCode` plus stdout and stderr byte counts only; the adapter counts those bytes and discards them.
- `executeForOutput(command, timeout: ...)` returns an `SshExecOutput` that carries fully decoded stdout and stderr **text**. It exists for tmux control output (`TmuxWorkspaceService`, `TmuxLiveHistoryController`), not for paste.

Byte-count-only results are therefore a property of `execute`/`SshExecResult`, not of the exec port as a whole. `TmuxPasteSshExecutor` never calls `executeForOutput`, so no paste result or paste exception can carry stdout/stderr content — but do not read "this port cannot return output text" into the boundary, because `executeForOutput` can.

The actual control on `executeForOutput` is a hard output bound rather than redaction: `maxStdoutBytes` (1 MiB default) and `maxStderrBytes` (64 KiB default) are enforced while collecting. Exceeding either limit closes the `SSHSession` and throws `SshExecOutputLimitException`, whose `toString()` reports only that a limit was exceeded, so a hostile or runaway remote command cannot make TeleMux buffer unbounded output.

`TmuxPasteSshExecutor.execute(request)` uses that port in a fixed order:

1. `client.execute(request.command)`;
2. `channel.writeStdin(request.stdinBytes)`;
3. `channel.closeStdin()`;
4. `channel.wait(timeout: timeout).timeout(timeout)`;
5. return sanitized metadata when the exit code is zero.

The executor passes the timeout into `SshExecChannel.wait` and also applies a caller-side `Future.timeout`. This means a future adapter can use native timeout handling, while the tmux layer still cancels if `wait` never completes.

On write, stdin-close, wait-timeout, or generic wait failures, the executor calls `cancel()` and throws `TmuxPasteExecutionException`. Execute failures do not call `cancel()` because no channel is available yet. Non-zero exits throw a sanitized exception with the exit code but without stdout/stderr content.

`execute(request)` also accepts an optional `TmuxInputOperationGuard`. The executor re-checks `guard.isActive` before and after each step above; if the operation has been superseded while its channel was still being established or drained, it cancels the channel and throws `TmuxInputOperationCancelled` instead of a `TmuxPasteExecutionException`. That exception is a marker with no fields, so it exposes no pane, payload, command, or connection metadata. `TmuxPaneTerminalController` supplies the guard from its input-generation bookkeeping so a stale paste cannot land in a pane the user has since left.

`DartSsh2ExecClient` adapts an already-created `dartssh2` `SSHClient` to this port. For `execute(...)` it opens an `SSHSession` with `SSHClient.execute(command)`, writes stdin bytes with `SSHSession.stdin.add(...)`, closes stdin with `SSHSession.stdin.close()`, drains stdout and stderr as byte counts without retaining the bytes, waits for `SSHSession.done`, and reads `SSHSession.exitCode`. For `executeForOutput(...)` it instead buffers both streams through a bounded collector and returns their decoded text in `SshExecOutput`.

## How to use it

Build a paste request with the tmux command builder, then pass it to an executor that has an `SshExecClient` implementation:

```dart
final request = TmuxCommands.buildPasteRequest('%1', pastedText);
final result = await pasteExecutor.execute(request);
```

Production wiring can pass `SshConnectionSession.execClient` only after `SshConnectionLifecycle` has enforced SSH target resolution, mandatory host-key trust, and authentication. Workspace provider/controller wiring exists through `tmuxPasteExecutorFactoryProvider` and `TmuxWorkspaceController.pasteTextToSelectedPane()`, and the workspace screen can consume that path through its manual paste dialog.

The returned `TmuxPasteExecutionResult` exposes only metadata:

- `exitCode`;
- `pastedByteCount`;
- `bracketedPaste`;
- `stdoutByteCount`;
- `stderrByteCount`.

The exception contract is similarly narrow. `TmuxPasteExecutionException.toString()` includes only the failure kind and optional exit code.

## Constraints and gotchas

- `DartSsh2ExecClient` does not create sockets, verify host keys, authenticate, resolve targets, or persist credentials.
- `dartssh2 2.18.0` local package sources show `SSHSession.stdin.close()` as the EOF path for the remote process and `SSHSession.close()` as the full channel cancel path.
- End-to-end SSH/tmux runtime verification is still pending. Do not treat the adapter alone as production SSH readiness.
- If future runtime verification shows that exec stdin EOF is unsafe for `tmux load-buffer -`, use a lower-level SSH channel API instead. Do not fall back to embedding raw, escaped, base64, hex, or otherwise reversible paste payloads in shell command strings.
- Do not log `request.stdinBytes`, pasted text, reversible encodings, `request.command`, `request.target`, `request.bufferName`, stdout/stderr content, or SSH connection metadata from this path.
- `SshExecClient.executeForOutput` returns decoded stdout/stderr text. It is bounded, not redacted, so its callers own that text. Do not route paste payloads or paste results through it, and do not cite the paste path's byte-count-only results as an exec-port-wide guarantee.
- Tests use fakes only. They verify ordering, byte counts, empty payloads, non-zero exit, execute/write/close/wait failures, boundary timeout cancellation, and payload-safe exceptions.

## Related

- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Tmux Stdin Paste Requests](./security-tmux-stdin-paste-requests.md)
- [Dartssh2 Client Boundaries](./security-dartssh2-client-boundaries.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [Sensitive Data Redaction](./security-sensitive-data-redaction.md)
