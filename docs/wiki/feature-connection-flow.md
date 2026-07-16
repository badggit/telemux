# Connection Flow

## Overview

TeleMux has a Riverpod active-connection boundary that coordinates saved SSH
connection profiles with credential resolution, host-key trust, and
`SshConnectionLifecycle`. The UI can request a connection and host-key approval
without directly opening sockets or handling credential values.

## Where it lives

- `lib/providers/active_connection_provider.dart:25` defines the injectable credential resolver provider.
- `lib/providers/active_connection_provider.dart:36` defines the shared SSH-target resolver provider.
- `lib/providers/active_connection_provider.dart:43` defines the injectable connection starter provider.
- `lib/providers/active_connection_provider.dart:65` defines `activeConnectionProvider`.
- `lib/providers/active_connection_provider.dart:71` defines `ConnectionCredentialResolver`.
- `lib/providers/active_connection_provider.dart:75` defines `ConnectionSessionStarter`.
- `lib/providers/active_connection_provider.dart:87` defines `ActiveConnectionStatus`.
- `lib/providers/active_connection_provider.dart:132` defines `HostKeyApprovalRequest`.
- `lib/providers/active_connection_provider.dart:160` defines `ActiveConnectionState`.
- `lib/providers/active_connection_provider.dart:262` defines `ActiveConnectionController`.
- `lib/providers/active_connection_provider.dart:541` defines `SshConnectionProfileCredentialResolver`.
- `lib/providers/active_connection_provider.dart:595` defines `SshLifecycleConnectionSessionStarter`.
- `lib/screens/connections/connection_profiles_screen.dart:208` defines `_ConnectionProfileTile`, which wires connection actions into profile tiles.
- `lib/screens/connections/connection_profiles_screen.dart:1021` defines `_isLastProfileForTarget`; `:1036` defines `_forgetHostKeySafely`.
- `lib/widgets/ssh/host_key_approval_sheet.dart:4` defines `HostKeyApprovalSheet`.
- `test/providers/active_connection_provider_test.dart:10` covers provider state transitions.
- `test/screens/connections/connection_profiles_screen_test.dart:17` covers profile-screen password enrollment and connection actions.

## How it works

`ActiveConnectionController` exposes these states:

- `disconnected`
- `connecting`
- `hostKeyNeedsApproval`
- `connected`
- `failed`

The controller keeps the real `SshConnectionSession` private. `ActiveConnectionState.connected` exposes only the resulting `SshExecClient`, and `hasUsableSession` is true only after a real session exists.

The production starter flow is:

1. `SshLifecycleConnectionSessionStarter` validates basic profile fields before any credential lookup. Empty host, empty username, and invalid ports become `invalidOptions`.
2. It resolves and validates the explicit SSH target through the injected resolver before any credential lookup. Invalid or unresolved targets become `targetRejected`.
3. `SshConnectionProfileCredentialResolver` maps password `ConnectionProfile.credentialReference` values to typed SSH credential references.
4. Missing or blank credential references become `credentialSetupPending`.
5. Private-key profiles connect through a two-socket flow: a no-secret host-key probe opens first, and PEM/passphrase material is read only after that gate passes, followed by a credentialed reconnect. See `security-ssh-credential-boundaries.md`, "Private-key connection".
6. `SshLifecycleConnectionSessionStarter` resolves credentials through the injected resolver only after the preflight passes.
7. It loads host-key pins through `HostKeyTrustRepository`.
8. It creates `SshConnectionLifecycle` with the same SSH-target resolver, `HostKeyTrustStore`, and `DartSsh2ConnectionBackend`.
9. `SshConnectionLifecycle.connect` remains the final production path that repeats validation/resolution and opens SSH sockets.

When a first-use host key is encountered, controller state moves to `hostKeyNeedsApproval`. The public approval request carries only:

- profile id
- profile label
- host-key type
- host-key fingerprint

The profile host and port needed for persistence stay inside the controller via the pending profile. `HostKeyApprovalSheet` only displays the profile label, key type, and fingerprint; approving passes the exact `HostKeyApprovalRequest` back to the controller. The controller verifies the exact pending request, including profile label equality, before persisting trust or reconnecting. The sheet does not persist anything by itself.

"First-use" means **zero pins exist for the canonical host and port** — nothing weaker. The key type is shown to the user as context, but it is metadata only and is never part of the trust decision; the decision is made on the fingerprint alone. A key that does not match any pin for that target is `hostKeyRejected`, never a fresh approval sheet, even when its key type has never been seen before. The controller passes the raw `profile.host` and the store canonicalises it, so an awkwardly spelled profile host still converges on the same pin. See [Host Key Trust Persistence](./security-host-key-trust-persistence.md).

Before replacing an active session, selecting another profile, disconnecting, or disposing the provider, the controller closes the previous session and suppresses close failures so exception strings cannot leak SSH, tmux, or credential data.

## Forgetting host trust

Each profile tile carries an always-visible `Forget host key` action
(`Icons.key_off_outlined`), placed before the delete button. It calls
`HostKeyTrustRepository.forgetHost` with the raw profile host and port;
`_forgetHostKeySafely` returns a bool rather than throwing, so a storage failure
becomes a `Host key trust unavailable` SnackBar instead of a crash or a leaked
detail. Success reports `Host key trust cleared`.

Deleting a profile also forgets its host trust, but **only when no other saved
profile targets the same canonical host and port** (`_isLastProfileForTarget`,
comparing via `HostKeyTrustStore.canonicalizeHost` plus an exact port match).
Siblings are read from `connectionProfilesProvider` *before* the deletion and
exclude the profile itself by id, because the tile's `ref` is dead once the
profile is gone. The forget runs after `deleteProfile` on a best-effort basis,
matching the existing credential-deletion style.

## How to use it

Connection UI should go through `activeConnectionProvider`:

```dart
await ref.read(activeConnectionProvider.notifier).connectProfile(profile);
final ActiveConnectionState state = ref.watch(activeConnectionProvider);
```

Only use `state.execClient` when `state.hasUsableSession` is true. Tests and future UI surfaces can override `activeConnectionStarterProvider` with a fake `ConnectionSessionStarter` to avoid real network traffic.

## Constraints and gotchas

- UI code must not instantiate `DartSsh2ConnectionBackend` directly.
- Credential values are never part of `ActiveConnectionState`.
- Runtime target preflight must happen before credential resolution so rejected targets do not cause secret reads.
- The profile screen disables connect only when a profile has no credential reference. `_canConnect` checks `credentialReference` alone and does not inspect `authMethod`; `authMethod` selects only the pending label ("Credential setup pending" vs "Private key setup pending"). Password and private-key profiles are equally connectable once enrolled.
- The profile form enrolls password credentials before saving password-auth profiles; connection actions still consume only the saved opaque credential reference.
- The profile form enrolls private keys/passphrases and saves only the opaque reference; active connection actions consume that reference and connect through the two-socket probe-then-reconnect flow.
- Host-key approval state intentionally omits host and port. Persistence uses the private pending profile held by the controller.
- `HostKeyApprovalSheet` is display-only and callback-only. It does not load, save, or log host-key trust data.
- Private-key passphrase references are not stored on `ConnectionProfile`. The profile keeps only the private-key reference, and `_privateKeyRefFor` derives the passphrase reference from it. PEM/passphrase material is still read only after target resolution and the host-key probe gate; keep that ordering when editing the starter.

## Update — 2026-07-04

This section's earlier position — that private-key connect was pending a reviewed flow — is superseded. Private-key connect is implemented. The requirement it stated still holds and is how the flow is built: the guard was not simply removed. `_connectPrivateKeyProfile` maps the saved opaque private-key reference without reading secure storage, runs the host-key gate via `lifecycle.checkHostKey(...)` on a no-secret first socket, and only then materializes `SshKeyPairAuthOptions`. Private-key credential resolution is still eager once called, which is exactly why the gate precedes it.

The normal `SshConnectionLifecycle.connect` host-key verification remains the final authenticated-connection guard on the second socket. The residual TOCTOU gap between the probe socket and the authenticated reconnect is explicitly accepted and recorded in `security-ssh-credential-boundaries.md`, "Private-key connection".

## Related

- [Connection Profiles](./feature-connection-profiles.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [SSH Credential Boundaries](./security-ssh-credential-boundaries.md)
- [Host Key Trust Persistence](./security-host-key-trust-persistence.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
