# SSH Credential Boundaries

## Overview

TeleMux keeps SSH passwords, private keys, and passphrases behind a reviewed credential boundary. The credential layer converts opaque credential references into `SshAuthOptions`, while the SSH lifecycle remains responsible for target validation, host-key trust, and authenticated session exposure. Password and private-key profiles both connect through that lifecycle; the private-key path adds a no-secret host-key probe ahead of the credential read.

## Where it lives

- `lib/services/ssh/ssh_connection_lifecycle.dart:15` defines `SshPasswordProvider`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:23` defines `SshPasswordAuthOptions`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:29` defines `SshKeyPairAuthOptions`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:36` defines `_SshHostKeyCheckAuthOptions`, the no-secret probe auth shape.
- `lib/services/ssh/ssh_connection_lifecycle.dart:74` defines `SshConnectionFailureKind`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:91` defines sanitized `SshConnectionException`.
- `lib/services/ssh/ssh_connection_lifecycle.dart:184` defines `SshConnectionLifecycle.checkHostKey`, the no-secret host-key probe.
- `lib/services/ssh/ssh_connection_lifecycle.dart:476` maps auth options into the `dartssh2` `SSHClient`.
- `lib/services/ssh/ssh_credentials.dart:13` defines `SshCredentialRef`.
- `lib/services/ssh/ssh_credentials.dart:17` defines `SshPasswordCredentialRef`.
- `lib/services/ssh/ssh_credentials.dart:25` defines `SshPrivateKeyCredentialRef`.
- `lib/services/ssh/ssh_credentials.dart:35` defines `SshCredentialFailureKind`.
- `lib/services/ssh/ssh_credentials.dart:49` defines sanitized `SshCredentialException`.
- `lib/services/ssh/ssh_credentials.dart:62` defines `SshCredentialProvider`.
- `lib/providers/active_connection_provider.dart:636` defines `_connectPrivateKeyProfile`, the shipped probe-then-connect private-key path.
- `lib/providers/sensitive_value_store_provider.dart:41` defines the production `sensitiveValueStoreProvider`.
- `lib/services/ssh/credential_reference_generator.dart:4` defines the password credential reference prefix.
- `lib/services/ssh/credential_reference_generator.dart:6` defines the private-key credential reference prefix.
- `lib/services/ssh/credential_reference_generator.dart:8` defines the derived private-key passphrase reference prefix.
- `lib/services/ssh/credential_reference_generator.dart:32` defines `CredentialReferenceGenerator`.
- `lib/providers/credential_enrollment_provider.dart:13` defines the Riverpod-facing sensitive-value-store provider.
- `lib/providers/credential_enrollment_provider.dart:24` defines `credentialEnrollmentProvider`.
- `lib/providers/credential_enrollment_provider.dart:41` defines password enrollment failure kinds.
- `lib/providers/credential_enrollment_provider.dart:62` defines `CredentialEnrollmentService`.
- `lib/providers/credential_enrollment_provider.dart:32` defines `privateKeyCredentialEnrollmentProvider`.
- `lib/providers/credential_enrollment_provider.dart:121` defines private-key enrollment failure kinds.
- `lib/providers/credential_enrollment_provider.dart:145` defines `PrivateKeyCredentialEnrollmentService`.
- `lib/services/security/sensitive_value_store.dart:1` defines the secret-value storage port.
- `lib/services/security/flutter_secure_storage_adapter.dart:52` defines `FlutterSecureSensitiveValueStore`.
- `test/services/ssh/credential_reference_generator_test.dart:25` covers private-key reference generation and passphrase-reference derivation.
- `test/providers/credential_enrollment_provider_test.dart:166` covers storage-only private-key enrollment behavior.
- `docs/security/dependency-inventory.md:41` records `flutter_secure_storage` as the platform-backed secret store dependency.
- `docs/security/dependency-inventory.md:45` records `shared_preferences` as non-secret settings storage only.

## How it works

The lifecycle consumes three authentication shapes, of which the credential layer produces two:

- `SshPasswordAuthOptions` carries an `SshPasswordProvider` callback. The production backend passes that callback to `dartssh2` as `onPasswordRequest`.
- `SshKeyPairAuthOptions` carries already parsed `SSHKeyPair` identities. It does not parse PEM, read passphrases, or fetch key material.
- `_SshHostKeyCheckAuthOptions` is library-private and carries nothing. `_createClient` maps it to neither `identities` nor `onPasswordRequest`, which is what makes `checkHostKey` a no-secret probe. The credential layer never returns it.

The credential layer has two reference shapes:

- `SshPasswordCredentialRef` points to a password secret key.
- `SshPrivateKeyCredentialRef` points to a private-key secret key and an optional passphrase secret key.

`SshCredentialProvider.resolve(ref)` validates refs and returns `SshAuthOptions`. Both reference shapes read their secret **eagerly, inside `resolve`**:

- Password refs read the password during `resolve` and return an `SshPasswordAuthOptions` whose `passwordProvider` is `() => Future<String>.value(password)`. The callback only replays the already-materialized value; it does not reach storage. This is deliberate. The store behind `resolve` is biometric-bound, so a lazy read would fire a fingerprint prompt from inside `onPasswordRequest`, mid-SSH-handshake, where a slow or cancelled prompt would stall or break the handshake. Reading eagerly keeps the unlock prompt on the caller's side of the connect boundary. A missing or empty secret therefore also surfaces as `SshCredentialException(missingSecret)` from `resolve` rather than from the callback.
- Private-key refs read the private key and optional passphrase during `resolve`, parse PEM through `SSHKeyPair.fromPem` by default, and return `SshKeyPairAuthOptions`.

Because neither shape is storage-lazy, the ordering rule is the same for both: `resolve` must not be called before the target has resolved and the host-key gate for that profile has passed. The connection flow enforces this rather than relying on callback timing.

`SshConnectionException.toString()` returns only the failure kind. It does not include host, username, target address, password, private key, passphrase, host-key fingerprint, stdout/stderr, or underlying exception text.

`SshCredentialException.toString()` also returns only the credential failure kind. It does not include storage keys, secret values, parser exception text, PEM contents, or passphrases.

## How to use it

Use opaque references rather than carrying secret values in UI or shared state:

```dart
final passwordRef = SshPasswordCredentialRef(passwordKey: 'credential-id');
```

Resolve the ref through `SshCredentialProvider`, then pass the returned auth options into `SshConnectionLifecycle` only after the selected UI flow has enforced the intended SSH-target and host-key ordering:

```dart
final auth = await credentialProvider.resolve(passwordRef);
final session = await lifecycle.connect(
  SshConnectionOptions(
    host: host,
    port: port,
    username: username,
    auth: auth,
  ),
);
```

Provider implementations must use platform-backed secure storage for secret values. `shared_preferences` may store only non-secret settings and must not store SSH passwords, private keys, passphrases, terminal content, pasted text, tmux output, sensitive paths, or sensitive connection metadata.

`FlutterSecureSensitiveValueStore` is the current Android platform adapter for `SensitiveValueStore`. It uses the shared TeleMux secure-storage client and exposes only read, write, and delete operations. It is not what production callers resolve, though: `sensitiveValueStoreProvider` wraps it in `BiometricBoundSensitiveValueStore`, and both the enrollment writers (`credentialEnrollmentValueStoreProvider` watches `sensitiveValueStoreProvider`) and the connect-time reader resolve their store from that single provider, so the encryption decorator applies symmetrically to reads and writes. The raw adapter is used undecorated only for the wrapped-DEK blob, which must not recurse back through the decorator.

Credential storage keys must be opaque non-sensitive identifiers. Do not encode hostnames, usernames, display names, paths, tmux session names, or raw connection labels into secure-storage key names; platform storage errors can expose key names even when values and app-level exceptions remain sanitized.

Password enrollment uses `CredentialEnrollmentService`. It accepts a non-empty password string, generates an opaque `telemux.ssh.password.v1.<token>` reference through `CredentialReferenceGenerator`, writes the password value only through `SensitiveValueStore.write`, and returns the generated reference for profile wiring. It also exposes `deletePasswordCredential(reference)` for rollback and profile-deletion cleanup.

Private-key enrollment uses `PrivateKeyCredentialEnrollmentService`. It accepts pasted PEM text and an optional passphrase, trims only the PEM container, treats an empty passphrase string as absent, validates encrypted-vs-passphrase state through an injectable validator backed by `dartssh2` by default, writes the PEM only to `SensitiveValueStore`, and returns only the opaque private-key reference for profile wiring. If a passphrase is present and required, it is stored under a deterministic derived passphrase reference; the profile stores only the private-key reference.

`CredentialReferenceGenerator` uses random or injectable entropy and base64url tokens. It has no host, username, display-name, path, profile id, fingerprint, public-key, or label inputs, so generated references cannot accidentally encode connection metadata. The private-key passphrase reference is derived by replacing the private-key prefix with the passphrase prefix while keeping the same opaque token.

The connection profile form can enroll private-key PEM/passphrase values, but it keeps them transient to the modal controllers. It clears those controllers on success, validation or save failure, auth-method switch, cancellation, unmount cleanup, and dispose. User-facing errors are typed and sanitized; raw PEM, passphrase, parser text, storage keys, host, username, display name, and platform exception strings must not be surfaced.

Private-key enrollment writes secret values and returns a reference; it does not itself connect. Connection is a separate, implemented step described below.

## Private-key connection

Private-key profiles connect. `SshLifecycleConnectionSessionStarter.connect` routes any profile whose `authMethod` is `ConnectionProfileAuthMethod.privateKey` to `_connectPrivateKeyProfile`, which orders the flow so no key material is read before the observed host key is trusted:

1. Resolve and validate the SSH target, shared with the password path.
2. Load the host-key trust store and build the lifecycle.
3. Run `lifecycle.checkHostKey(SshHostKeyCheckOptions(...), target: target)`. This opens a first socket that carries **no secret material**: `checkHostKey` passes `_SshHostKeyCheckAuthOptions`, so `_createClient` supplies neither `identities` nor `onPasswordRequest`, while the mandatory `onVerifyHostKey` backed by `HostKeyTrustStore` still runs. Authentication failure or timeout after an accepted host key is tolerated here because authenticating is not the probe's purpose. The probe connection is closed either way, and an unknown or mismatched key throws a typed `SshConnectionException` before step 4.
4. Only after that gate passes, resolve the credential. This is the first read of the PEM and passphrase, and the first `SSHKeyPair.fromPem(...)` parse.
5. Call `lifecycle.connect(...)` with the same resolved target. This opens a second socket and re-verifies the host key against the same trust store before authenticating.

This is the two-socket "no-secret probe followed by a credentialed reconnect" option, and it supersedes this document's earlier position that private-key connection was blocked. It was chosen because `dartssh2 2.18.0` requires `SSHKeyPair` identities at `SSHClient` construction time and exposes no late-identity injection point, so a strict same-socket "trust first, then materialize" flow is not expressible through the public API.

The explicitly accepted residual risk is the TOCTOU gap between the two sockets. The probe and the credentialed connection are separate TCP connections, so a host that changes identity between them is caught by the second socket's host-key verification rather than by the probe. The probe's value is that unknown or mismatched **first** observations are rejected before any secret is read.

## Update — 2026-07-04

The 2026-07-04 release-evidence pass did not change the credential boundary model. It confirmed that production source review and targeted debug/release APK scans found no exact forbidden markers for telemetry, analytics, crash reporting, hosted fonts, `url_launcher`, file-picker packages, third-party app branding, or known external asset domains. `shared_preferences` remains documented and reviewed as non-secret settings storage only; SSH passwords, private keys, and passphrases remain constrained to platform-backed secure storage adapters.

Residual credential evidence is still pending. Real-device secure-storage behavior, platform error surfaces, release signing evidence, and runtime packet-capture evidence still need verification before making stronger operational claims.

## Constraints and gotchas

- Credential providers must not read secrets before target resolution succeeds.
- Credential providers must not read private-key PEM or passphrases before the private-key host-key gate succeeds.
- Password enrollment must write values only through `SensitiveValueStore`; passwords must not be kept in provider state.
- Password enrollment write/delete failures are mapped to `CredentialEnrollmentException` with sanitized typed failure kinds.
- Delete cleanup accepts only password credential references for the configured generator prefix.
- Private-key enrollment must validate PEM before writing secret values.
- Private-key enrollment write failures are mapped to `PrivateKeyCredentialEnrollmentException` with sanitized typed failure kinds. If the PEM write succeeds and the passphrase write fails, the service best-effort deletes the PEM reference before returning `writeFailed`.
- Private-key cleanup accepts only private-key credential references, deletes both the private-key reference and derived passphrase reference, and must not accept password references.
- Private-key enrollment stores no PEM, passphrase, public key, fingerprint, key name, file path, host, username, display name, or profile id in profile metadata or normal preferences.
- Credential providers must not read private keys or passphrases for unknown, rejected, or mismatched host keys. `_connectPrivateKeyProfile` enforces this by running `checkHostKey` before `_resolveCredential`; keep that order when editing the starter.
- `dartssh2` requires public-key `SSHKeyPair` identities before constructing `SSHClient`, so avoiding private-key material before host-key trust requires the shipped two-phase capture flow. Any new private-key entry point must reuse it rather than call `lifecycle.connect` directly.
- Password auth is callback-based in `dartssh2`, but TeleMux's callback replays a value already read during `resolve`. The callback boundary is therefore not what keeps secrets behind the host-key gate; call ordering is.
- Both password and private-key resolution read secret material during `SshCredentialProvider.resolve`; callers must not resolve either ref before the chosen host-key boundary.
- TeleMux's `flutter_secure_storage` Android options use RSA OAEP key wrapping, AES-GCM storage, migration on algorithm changes, biometric enforcement disabled, and reset-on-error disabled. Real-device storage verification is still pending.
- Android backup and data extraction are disabled in the current manifest baseline, but release evidence still needs APK review and device verification.
- Biometric-bound storage **is** the current TeleMux baseline for SSH secrets. The production `sensitiveValueStoreProvider` (`lib/providers/sensitive_value_store_provider.dart:41`) is a `BiometricBoundSensitiveValueStore` that seals values through `SecretEnvelopeCodec` with a DEK from `BiometricDekManager`, wrapped by a native AndroidKeyStore KEK (`telemux.biometric.kek.v1`, `AES/GCM/NoPadding`, `android/app/src/main/kotlin/com/badggit/telemux/BiometricKeyStore.kt:264`). Do not confuse this with the `enforceBiometrics: false` option above: the binding is TeleMux's own decorator over the raw secure store, not a `flutter_secure_storage` feature.
- Biometric unlock failures reach callers as credential failure kinds, not platform text. `SshCredentialProvider._readOptional` maps any `BiometricKeyException` — cancelled prompt, or no usable strong biometric — to `SshCredentialFailureKind.unlockRequired` (`ssh_credentials.dart:43`), and `SecretEnvelopeException(tampered)` to `SshCredentialFailureKind.unlockInvalidated` (`ssh_credentials.dart:46`), meaning the secret can no longer be decrypted (most likely device biometrics changed) and the credential must be re-enrolled. Other envelope failures collapse to `readFailed`. `SshLifecycleConnectionSessionStarter._resolveCredential` then re-maps those two kinds to `ActiveConnectionFailureKind.credentialUnlockRequired` and `credentialUnlockInvalidated`, and everything else to `credentialResolutionFailed`.
- `BiometricBoundSensitiveValueStore` fails closed and has no plaintext or legacy path. Writes always seal, and obtaining the DEK raises rather than storing plaintext when no usable strong biometric is available; reads require a well-formed envelope and throw `SecretEnvelopeException(malformed)` on anything else. `BiometricKeyChannel.status()` feeds `biometricAvailabilityProvider` for UI copy only — the store never consults it to decide whether to encrypt.
- Credential failures should map to dedicated sanitized failure kinds instead of exposing platform, PEM parsing, passphrase, or authentication exception text.

## Related

- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Dartssh2 Client Boundaries](./security-dartssh2-client-boundaries.md)
- [Sensitive Data Redaction](./security-sensitive-data-redaction.md)
- [Android Platform Baseline](./security-android-platform-baseline.md)
