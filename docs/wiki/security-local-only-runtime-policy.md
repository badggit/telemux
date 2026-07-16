# SSH Destination Policy

## Overview

TeleMux has an explicit SSH-only destination policy. Runtime networking is
limited to the DNS lookup needed for, and SSH connection to, a saved target
after the user explicitly starts that connection. Targets may be local or
public IP addresses and DNS hostnames. Mandatory SSH host-key verification and
user-approved pinning remain in force.

## Where it lives

- `AGENTS.md` defines the project-wide destination and host-key constraints.
- `lib/services/security/ssh_target_resolver.dart` validates and resolves the
  explicit target.
- `lib/services/ssh/ssh_connection_lifecycle.dart` opens SSH only after a
  usable target result and host-key check.
- `docs/security/local-only-network-policy.md` is the detailed security and
  release-evidence record; its historical filename is retained for link
  stability.

## Allowed network flow

```text
explicit user action
  -> saved IP address or DNS hostname
  -> optional DNS lookup for that hostname
  -> SSH socket to a resolved address
  -> mandatory host-key verification / pinning
  -> authenticated tmux session
```

The flow may leave the local network, but it cannot create a new destination
without a selected profile and user action. A Live recovery requires explicit
resume confirmation before it may reconnect.

## Prohibited runtime behavior

- HTTP(S), WebSocket, cloud relay, external APIs, update checks, remote config,
  runtime fonts, hosted images/scripts/styles/metadata, or source-code links;
- telemetry, analytics, advertising, crash reporting, or product metrics;
- automatic target discovery, background creation of SSH connections, or a
  connection to a host other than the selected profile;
- silent host-key acceptance, changed-key continuation, or secret logging.

## Evidence and limitations

Static source review, dependency review, manifest review, tests, and APK scans
help show that no unrelated network surface is present, but do not prove
runtime behavior. Release evidence must retain packet capture from exercised
connections and show only necessary DNS traffic and SSH to the selected target.
It must also demonstrate that first-use host-key approval and mismatched-key
rejection work as documented.

Mismatched-key rejection is decided by **fingerprint** scoped to the canonical
host and port; the key type is recorded metadata and is never part of the
decision. Release evidence must therefore cover both directions of that rule:
a different key offered under a **previously unseen key type** must be rejected
(it must not present a first-use approval sheet), and the **same** RSA key
re-offered under a renegotiated signature algorithm — `ssh-rsa` vs
`rsa-sha2-256` vs `rsa-sha2-512`, same fingerprint — must reconnect without a
prompt. See [Host Key Trust Persistence](./security-host-key-trust-persistence.md).

## Related

- [SSH Target Resolution](./security-local-target-policy.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Dartssh2 Client Boundaries](./security-dartssh2-client-boundaries.md)
