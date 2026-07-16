# SSH Connection Lifecycle

## Overview

TeleMux has a small SSH connection lifecycle layer that turns an explicit resolved SSH target into an authenticated `SshExecClient`. The layer exists so socket creation, host-key trust, authentication, and exec-client exposure stay behind one security boundary.

## Where it lives

- `lib/services/ssh/ssh_connection_lifecycle.dart:19` defines `SshAuthOptions`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:40` defines `SshConnectionOptions`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:91` defines sanitized `SshConnectionException`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:108` defines the fake-testable `SshConnectionBackend` port.
- `lib/services/ssh/ssh_connection_lifecycle.dart:129` defines `SshConnectionSession`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:147` defines `SshConnectionLifecycle`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:403` defines `DartSsh2ConnectionBackend`.
- `test/services/ssh/ssh_connection_lifecycle_test.dart:11` covers the lifecycle with fakes.

## How it works

`SshConnectionLifecycle.connect(options)` follows this order:

1. Trim and validate the host, username, port, auth options, and timeouts.
2. Resolve and validate the explicit target before opening an SSH socket.
3. Reject invalid or unresolved targets before any SSH socket is opened.
4. Pass a resolved `InternetAddress` into `SshConnectionBackend.connect`.
5. Provide a mandatory host-key verifier backed by `HostKeyTrustStore`.
6. Await authentication with an executor-side timeout.
7. Return `SshConnectionSession.execClient` only after the host key is accepted and authentication succeeds.

Unknown or mismatched host keys close the backend connection and throw a typed `SshConnectionException` before an exec client is exposed. Target rejection, connection failure, authentication failure, and authentication timeout also map to typed `SshConnectionFailureKind` values.

`DartSsh2ConnectionBackend` is the production backend. It calls `SSHSocket.connect(address.address, port, timeout: timeout)` only after `SshConnectionLifecycle` has already validated the target. It then constructs `SSHClient` with a mandatory `onVerifyHostKey`, `disableHostkeyVerification: false`, no debug/trace callbacks, and an exec adapter exposed as `DartSsh2ExecClient`.

## How to use it

Wire the lifecycle with the SSH target resolver, host-key trust store, and `dartssh2` backend:

```dart
final lifecycle = SshConnectionLifecycle(
  targetResolver: SshTargetResolver(
    addressResolver: const SystemSshTargetAddressResolver(),
  ),
  hostKeyTrustStore: hostKeyTrustStore,
  backend: const DartSsh2ConnectionBackend(),
);

final session = await lifecycle.connect(
  SshConnectionOptions(
    host: connectionHost,
    port: connectionPort,
    username: connectionUsername,
    auth: SshPasswordAuthOptions(
      passwordProvider: passwordProvider,
    ),
  ),
);

final execClient = session.execClient;
```

For key authentication, `SshKeyPairAuthOptions` takes already parsed `SSHKeyPair` values. `SshCredentialProvider` owns the current private-key PEM and passphrase reference boundary, while approval UI flows and production secure-storage adapters remain outside this lifecycle layer.

## Constraints and gotchas

- Do not call `DartSsh2ConnectionBackend` directly from UI or feature code. Use `SshConnectionLifecycle` so target resolution and host-key trust happen first.
- `SshConnectionException.toString()` is intentionally sanitized. It includes only the failure kind, not the host, username, target address, credentials, stdout/stderr, or underlying exception text.
- `SshConnectionException.hostKey` may carry the observed key type and fingerprint for an explicit trust decision UI. Do not write that evidence to logs. The key type is **presentation metadata only** — the trust decision is made by `HostKeyTrustStore` on the fingerprint alone, scoped to the canonical host and port. Never reintroduce key-type scoping here or in the store; see [Host Key Trust Persistence](./security-host-key-trust-persistence.md).
- The lifecycle does not persist credentials or decide how the user approves first-use host keys. Credential references and parsing live in `SshCredentialProvider`.
- Tests are fake-based. They cover ordering, invalid and unresolved target rejection before socket open, DNS resolution and socket-only fallback, accepted and rejected host keys, authentication failures, timeouts, close behavior, and sanitized exceptions. End-to-end SSH server verification is still a separate evidence step.

## Related

- [Dartssh2 Client Boundaries](./security-dartssh2-client-boundaries.md)
- [SSH Credential Boundaries](./security-ssh-credential-boundaries.md)
- [Host Key Trust Persistence](./security-host-key-trust-persistence.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [SSH Target Resolution](./security-local-target-policy.md)
- [Tmux Paste SSH Executor](./security-tmux-paste-ssh-executor.md)

## Update — 2026-07-06

The lifecycle now also vends an **interactive PTY capability** beside
`SshExecClient`, for the streaming terminal. `SshBackendConnection` gained
`SshInteractiveClient get interactiveClient` (implemented by
`_DartSsh2BackendConnection` as `DartSsh2InteractiveClient(_client)`),
re-exposed on `SshConnectionSession.interactiveClient`, threaded onto
`ActiveConnectionState.connected(...)`, and surfaced by
`activeInteractiveClientProvider`.

Security-relevant properties:
- It reuses the **same authenticated, long-lived `SSHClient`** — `client.shell(...)`
  opens a new channel, not a new socket — so it inherits the exact target-resolution →
  host-key → auth gate sequence with no bypass and no new gate.
- Its errors are sanitized the same way: `SshInteractiveException` carries only a
  `SshInteractiveFailureKind` enum (no host, pane, command, or payload).
- Consumers still receive only the capability objects; the raw `SSHClient` stays
  private. See [Streaming Terminal](./feature-streaming-terminal.md).

## Update — 2026-07-12: guarded active-session recovery

`ActiveConnectionController.recoverProfile` is the recovery entry point used by
the pane-targeted Live supervisor. It resolves the saved profile reference only
when recovery is needed, then reuses the normal connection flow: SSH-target
preflight, credential boundary, mandatory trusted-host verification, and
authenticated session creation. It returns a typed, sanitized outcome rather
than a raw SSH or platform exception.

The Live supervisor always tries to open a replacement PTY on the currently
authenticated session before it requests this full recovery. A changed or
unapproved host key becomes a host-key-approval outcome, not an automatic trust
decision. Missing profiles, rejected or unresolved targets, authentication failures,
and superseded operations remain distinct generic failure categories; none may
fall through to a different active profile or pane. Generation ownership and
bounded retries prevent old transport callbacks or repeated Reconnect taps from
publishing a replacement after an explicit exit.
