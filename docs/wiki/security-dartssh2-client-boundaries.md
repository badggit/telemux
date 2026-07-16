# Dartssh2 Client Boundaries

## Overview

TeleMux uses `dartssh2` as the reviewed SSH library, but the package does not enforce TeleMux's explicit SSH-only destination policy by itself. Production connection code must wrap `dartssh2` so sockets are opened only after target validation and resolution, host keys are never accepted implicitly, and credentials stay behind reviewed providers.

## Where it lives

- `pubspec.yaml:13` pins `dartssh2` to `2.18.0`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:147` defines `SshConnectionLifecycle`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:403` defines `DartSsh2ConnectionBackend`.
- `lib/services/ssh/dartssh2_exec_client.dart:9` adapts an already-created `SSHClient` to `SshExecClient`.
- `dartssh2 2.18.0` package source `lib/src/socket/ssh_socket.dart:12` defines `SSHSocket.connect`.
- `dartssh2 2.18.0` package source `lib/src/socket/ssh_socket_io.dart:12` calls `Socket.connect`.
- `dartssh2 2.18.0` package source `lib/src/ssh_client.dart:204` defines the `SSHClient` constructor.
- `dartssh2 2.18.0` package source `lib/src/ssh_transport.dart:36` defines `SSHHostkeyVerifyHandler`.

## How it works

`SSHSocket.connect(host, port)` delegates to the platform socket implementation. On IO platforms, that path calls `Socket.connect(host, port, timeout: timeout)`. `SshConnectionLifecycle` therefore validates and resolves the user target before the backend calls `SSHSocket.connect`.

`SSHClient` starts the SSH transport from an already-open socket and accepts authentication callbacks and key material:

- `username`;
- `identities` for public-key authentication;
- `onPasswordRequest` for password authentication;
- `onUserInfoRequest` for keyboard-interactive authentication;
- `onVerifyHostKey` for host-key verification;
- `printDebug` and `printTrace` debug callbacks;
- `disableHostkeyVerification`.

The package's host-key callback receives the negotiated key type and a UTF-8 encoded OpenSSH-style SHA256 fingerprint. If `onVerifyHostKey` is `null`, `dartssh2` accepts the host key automatically. TeleMux production code must always provide `onVerifyHostKey` and must keep `disableHostkeyVerification` set to `false`.

## Update — 2026-07-04

Local `dartssh2 2.18.0` source inspection confirmed that, when already-parsed `SSHKeyPair` identities are supplied to `SSHClient`, the SSH transport verifies the host key before user authentication and public-key signing on that same socket. The relevant order is: `SSHTransport` calls `onVerifyHostKey`, marks the host key verified, invokes transport-ready handling, and only then does `SSHClient` request user authentication.

That same source review also confirmed a boundary limitation: public-key identities are supplied to `SSHClient` at construction time. The public API does not provide a late identity injection point after host-key verification. Therefore TeleMux cannot satisfy a strict "read private-key material only after same-socket host-key trust" rule with the current public `dartssh2` API alone.

That limitation left two options: add a reviewed staged-auth backend boundary, or explicitly accept a no-secret probe followed by a credentialed reconnect. TeleMux took the second option, and it is now the shipped private-key path: `SshLifecycleConnectionSessionStarter._connectPrivateKeyProfile` (`lib/providers/active_connection_provider.dart:636`) runs `SshConnectionLifecycle.checkHostKey(...)` on a first socket with no secret material, and only resolves the credential and calls `lifecycle.connect(...)` after that gate passes. The probe design reduces secret reads for unknown or mismatched first observations, but it cannot remove the TOCTOU gap between sockets.

## How to use it

The safe production order implemented by `SshConnectionLifecycle` is:

1. Validate and resolve the explicit user target.
2. Choose a resolved candidate address.
3. Open an `SSHSocket` only for that candidate through `DartSsh2ConnectionBackend`.
4. Create `SSHClient` with a mandatory `onVerifyHostKey` callback.
5. Reject unknown or mismatched host keys unless the user explicitly approved or pinned the fingerprint.
6. Load credentials only through reviewed credential providers.
7. Return `SshConnectionSession` only after authentication completes.
8. Adapt the authenticated client with `DartSsh2ExecClient` for exec-only flows.

## Constraints and gotchas

- Never call `SSHSocket.connect` with an empty, URI-shaped, malformed, or unresolved target, or with a destination that was not selected by the user.
- Do not rely on `dartssh2` defaults for host-key verification. A missing `onVerifyHostKey` accepts the server key.
- Do not set `disableHostkeyVerification` to `true` in production paths.
- Leave `printDebug` and `printTrace` unset unless a separate sanitized logging design is approved.
- `DartSsh2ConnectionBackend` defaults `keepAliveInterval` to `null`; enabling automatic keep-alive needs a separate reviewed decision because background connection maintenance is outside the current baseline.
- `dartssh2` exports SFTP, forwarding, and HTTP-over-SSH helpers. Those capabilities are outside the current production baseline and require separate review before use.
- Public-key authentication requires key material to be available before constructing `SSHClient`; first-use private-key connection needs a reviewed staged-auth backend or an explicitly accepted no-secret probe followed by a second credentialed connection after approval. TeleMux ships the probe-then-reconnect variant; see [SSH Credential Boundaries](./security-ssh-credential-boundaries.md).
- `DartSsh2ExecClient` is not a connection lifecycle wrapper. Use `SshConnectionLifecycle` and `DartSsh2ConnectionBackend` before exposing its exec client to tmux code.

## Related

- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [SSH Target Resolution](./security-local-target-policy.md)
- [Tmux Paste SSH Executor](./security-tmux-paste-ssh-executor.md)
