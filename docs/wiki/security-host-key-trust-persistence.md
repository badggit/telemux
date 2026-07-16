# Host Key Trust Persistence

## Overview

TeleMux has a fake-tested persistence boundary for SSH host-key pins. It keeps runtime trust decisions in `HostKeyTrustStore` while loading and saving pinned keys through a storage port whose failures are mapped to sanitized repository errors.

## Where it lives

- `lib/services/security/host_key_trust_store.dart:49` defines `HostKeyTrustStore`.
- `lib/services/security/host_key_trust_store.dart:55` defines `HostKeyTrustStore.restore`.
- `lib/services/security/host_key_trust_store.dart:69` defines `HostKeyTrustStore.canonicalizeHost`.
- `lib/services/security/host_key_trust_store.dart:78` defines `HostKeyTrustStore.check`.
- `lib/services/security/host_key_trust_store.dart:105` defines `HostKeyTrustStore.accept`.
- `lib/services/security/host_key_trust_store.dart:131` defines `HostKeyTrustStore.removeTarget`.
- `lib/services/security/host_key_trust_codec.dart:5` defines `HostKeyTrustCodec`.
- `lib/services/security/host_key_trust_codec.dart:29` defines `JsonHostKeyTrustCodec`.
- `lib/services/security/host_key_trust_repository.dart:4` defines `SecureHostKeyTrustStorage`.
- `lib/services/security/host_key_trust_repository.dart:12` defines `HostKeyTrustRepository`.
- `lib/services/security/host_key_trust_repository.dart:22` defines `HostKeyTrustRepository.forgetHost`.
- `lib/services/security/host_key_trust_repository.dart:45` defines `PersistedHostKeyTrustRepository`.
- `lib/services/security/flutter_secure_storage_adapter.dart:75` defines `FlutterSecureHostKeyTrustStorage`.
- `test/services/security/host_key_trust_store_test.dart` covers the trust rule and canonicalisation.
- `test/services/security/host_key_trust_codec_test.dart:5` covers codec behavior.
- `test/services/security/host_key_trust_repository_test.dart:7` covers repository behavior.
- `test/services/security/flutter_secure_storage_adapter_test.dart:48` covers the secure-storage host-key adapter boundary.

## The trust rule: fingerprint scoped to (canonical host, port)

Trust is decided by **fingerprint**, scoped to the canonical host and the port.
`keyType` is recorded metadata only — it is never part of the identity a
decision is made on. `check` and `accept` mirror each other exactly:

| Store state for the target | `check` | `accept` |
|---|---|---|
| zero pins | `needsApproval` | `stored` |
| fingerprint matches **any** pin for that target | `accepted` (no mutation) | `alreadyTrusted` (no mutation) |
| pins exist, no fingerprint match | `rejected` (no mutation) | `rejected` (no mutation) |

**Why the rule cannot be algorithm-aware.** The fingerprint is a SHA256 over the
key blob, but the reported type is the *negotiated signature algorithm*. One RSA
host key legitimately presents as `ssh-rsa`, `rsa-sha2-256`, or `rsa-sha2-512`
across sessions with an **identical** fingerprint. Scoping trust by key type
would therefore reject a legitimate reconnect after an algorithm renegotiation.
It would also do the reverse and worse: an attacker offering a different key
under a type never seen before would land in the zero-pins branch and be shown a
benign **first-use approval sheet** instead of a mismatch rejection. Keying on
the fingerprint alone closes that algorithm-switch MITM.

## How it works

`JsonHostKeyTrustCodec` serializes host-key pins as a versioned JSON document with normalized host, port, key type, and fingerprint fields. It rejects malformed documents, unsupported versions, invalid ports, and empty required fields through sanitized `HostKeyTrustCodecException` values.

`HostKeyPin.normalized` canonicalises `host` through `HostKeyTrustStore.canonicalizeHost`
(`SshTargetResolver.normalizeHostCandidate`, falling back to trim + lowercase).
This is the **single** canonicalisation shared by approval, verification,
restore, and forget, so a profile spelled `HOST.local.` and a resolver-normalised
`host.local` converge on one pin instead of silently splitting into two.

`PersistedHostKeyTrustRepository` owns the load/save/clear/forget workflow:

1. Read an encoded document from `SecureHostKeyTrustStorage`.
2. Decode pins with `HostKeyTrustCodec`.
3. Rebuild a `HostKeyTrustStore` with `HostKeyTrustStore.restore` — **restoration, not re-approval**.
4. Save the current `HostKeyTrustStore.pins` through the codec.
5. Map storage and invalid-data failures to sanitized `HostKeyTrustRepositoryException` values.

**Loading is restoration, not re-approval.** `restore` replays no decision: it
never throws per record, and on a `(host, port, keyType)` collision the **earlier
record wins** while exact duplicates dedupe. Loading a document must not be able
to destroy it. This is deliberately distinct from failing closed, which is still
in force: a read failure still throws `readFailed`, and a document that cannot be
decoded at all still throws `invalidData`. A record-level conflict is not a
reason to discard a user's pins; an unreadable document is.

`forgetHost({host, port})` is the recovery path when a target legitimately
re-keys. It reads, no-ops without writing when the document is missing,
`restore`s, calls `removeTarget` (which canonicalises the host itself), and
saves **only when something was actually removed** — so forgetting a host that
was never pinned neither rewrites the document nor turns a storage fault into a
thrown `writeFailed`.

`FlutterSecureHostKeyTrustStorage` is the Android production adapter boundary. It stores the encoded host-key document under `telemux.host_key_trust.v1` through a `SecureStorageClient` backed by `flutter_secure_storage`.

## Forgetting trust

`Forget host key` is an explicit per-profile action on the connection-profile
tile. It calls `forgetHost` with the **raw** profile host and port; the store
canonicalises. Success and failure both surface as a SnackBar and never as a
crash or a leaked detail.

Deleting a profile also forgets its host trust, but **only if no other saved
profile targets the same canonical host and port** — compared via
`canonicalizeHost` plus an exact port match. Siblings are read before the
deletion, since the tile's `ref` is dead once the profile is gone. Two profiles
on the same host but different ports are different targets, so deleting one
leaves the other's trust intact.

## How to use it

Wire the repository with a reviewed storage adapter and codec:

```dart
final repository = PersistedHostKeyTrustRepository(
  storage: secureHostKeyStorage,
  codec: const JsonHostKeyTrustCodec(),
);

final trustStore = await repository.load();
await repository.save(trustStore);

// Recovery path after a legitimate re-key. The store canonicalises the host.
await repository.forgetHost(host: profile.host, port: profile.port);
```

## Constraints and gotchas

- `SecureHostKeyTrustStorage` is a port. The Android `flutter_secure_storage` adapter exists, but real-device persistence verification is still pending.
- Do not back `SecureHostKeyTrustStorage` with `shared_preferences`, plain files, logs, or analytics. Hostnames, ports, key types, and fingerprints are sensitive connection metadata.
- Hostnames and fingerprints can reveal sensitive local environment metadata; repository and codec exception strings intentionally omit raw storage data and underlying exception text.
- **Never make the trust decision key-type-aware.** It reads like a tightening and is the opposite: one host key aliases across `ssh-rsa`/`rsa-sha2-256`/`rsa-sha2-512`, so type-scoping both rejects legitimate reconnects and downgrades an attacker's unknown key from a rejection to a first-use approval sheet.
- **Loading must never throw on a record-level conflict.** Duplicate conflicting pins are restored with the earlier record winning; they are not invalid data. Read failures and undecodable documents still fail closed (`readFailed` / `invalidData`).
- Approval, verification, restore, and forget must all route through `HostKeyTrustStore.canonicalizeHost`. A raw string comparison anywhere on that path re-splits a target into two pins and quietly reopens first-use approval.
- Host-key persistence does not by itself approve unknown keys. First-use approval still needs explicit UI flow and user confirmation.
- A pin can only be dropped by an explicit user action (`Forget host key`, or deleting the last profile for the target). Nothing on the connect path removes a pin — `check` and `accept` never mutate on the `accepted`/`rejected` branches.

## Related

- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Dartssh2 Client Boundaries](./security-dartssh2-client-boundaries.md)
- [Sensitive Data Redaction](./security-sensitive-data-redaction.md)
- [SSH Credential Boundaries](./security-ssh-credential-boundaries.md)
- [Android Platform Baseline](./security-android-platform-baseline.md)
