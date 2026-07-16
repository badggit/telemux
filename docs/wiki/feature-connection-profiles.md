# Connection Profiles

## Overview

TeleMux has a connection-profile slice for SSH target metadata. The UI/state layer still has an in-memory repository available, and the durable profile persistence boundary now uses secure storage instead of `shared_preferences` or plain files.

## Where it lives

- `lib/models/connection_profile.dart:1` defines `ConnectionProfileAuthMethod`.
- `lib/models/connection_profile.dart:15` defines `ConnectionProfile`.
- `lib/models/connection_profile.dart:60` defines `ConnectionProfileDraft`.
- `lib/services/connections/connection_profile_validator.dart:4` defines validation fields.
- `lib/services/connections/connection_profile_validator.dart:11` defines validation reasons.
- `lib/services/connections/connection_profile_validator.dart:54` defines `ConnectionProfileValidator`.
- `lib/services/connections/connection_profile_repository.dart:6` defines `ConnectionProfileRepository`.
- `lib/services/connections/connection_profile_repository.dart:25` defines `InMemoryConnectionProfileRepository`.
- `lib/services/connections/connection_profile_codec.dart:5` defines the profile codec contract.
- `lib/services/connections/connection_profile_codec.dart:32` defines `JsonConnectionProfileCodec`.
- `lib/services/connections/secure_connection_profile_repository.dart:7` defines the secure-storage document key.
- `lib/services/connections/secure_connection_profile_repository.dart:30` defines `SecureConnectionProfileRepository`.
- `lib/providers/connection_profiles_provider.dart:11` defines the override-friendly secure-storage client provider for profile metadata.
- `lib/providers/connection_profiles_provider.dart:16` defines the profile codec provider.
- `lib/providers/connection_profiles_provider.dart:21` defines the profile id generator provider.
- `lib/providers/connection_profiles_provider.dart:30` defines the production repository provider.
- `lib/providers/connection_profiles_provider.dart:40` defines the async profile controller provider.
- `lib/providers/credential_enrollment_provider.dart:24` defines the password credential enrollment provider used by the profile form.
- `lib/providers/credential_enrollment_provider.dart:32` defines the private-key credential enrollment provider used by the profile form.
- `lib/screens/connections/connection_profiles_screen.dart:25` defines `ConnectionProfilesScreen`, which takes an optional `onConnected` handler.
- `lib/screens/connections/connection_profiles_screen.dart:464` defines profile deletion behavior in `_confirmAndDelete`.
- `lib/screens/connections/connection_profiles_screen.dart:529` defines the add-profile form `_ConnectionProfileForm`, opened by `_showConnectionProfileForm` at `:163`.
- `lib/widgets/security/authenticated_app_entry.dart:279` builds `ConnectionProfilesScreen` behind the biometric gate.
- `test/services/connections/connection_profile_validator_test.dart:5` covers validation behavior.
- `test/services/connections/connection_profile_repository_test.dart:6` covers repository behavior.
- `test/services/connections/connection_profile_codec_test.dart:5` covers profile document encoding and decoding.
- `test/services/connections/secure_connection_profile_repository_test.dart:10` covers secure repository storage behavior.
- `test/providers/connection_profiles_provider_test.dart:9` covers provider-level secure-storage persistence and repository override behavior.
- `test/screens/connections/connection_profiles_screen_test.dart:24` covers password/private-key enrollment, cleanup, and deletion behavior in the form.

## How it works

`ConnectionProfileDraft` is the UI/input shape. `ConnectionProfileValidator` turns a draft into a normalized `ConnectionProfile` when the draft is valid:

- host is trimmed and required;
- host must be a valid IP address or DNS hostname; runtime resolution is still required before connecting;
- username is trimmed and required;
- port must be in `1..65535`;
- display name falls back to the host when blank;
- optional credential references are trimmed;
- blank credential references are rejected.

`ConnectionProfileValidationException.toString()` is sanitized. It does not include the host, username, credential reference, or other raw profile metadata.

`InMemoryConnectionProfileRepository` stores profiles only for the current process. It validates every draft before saving, returns immutable profile lists, and supports deletion by id.

`JsonConnectionProfileCodec` encodes `List<ConnectionProfile>` as a versioned JSON document and decodes it with explicit shape checks. It preserves profile order and rejects malformed JSON, wrong schema, unsupported versions, unknown auth methods, invalid ports, blank required fields, blank ids, and blank credential references. Codec failures are typed and sanitized.

`SecureConnectionProfileRepository` implements `ConnectionProfileRepository` on top of `SecureStorageClient` with document key `telemux.connection_profiles.v1`. A missing storage value loads as an immutable empty list. Saving validates and normalizes the draft, assigns the generated id, appends the profile, and writes the full encoded document. Deleting a present id writes the updated document, deletes the document when the final profile is removed, and treats missing ids as no-op. Corrupt stored documents fail closed as sanitized `invalidData`; storage read/write/delete failures map to sanitized typed failures.

`connectionProfileRepositoryProvider` is wired to `SecureConnectionProfileRepository` in production. `connectionProfileStorageClientProvider`, `connectionProfileCodecProvider`, and `connectionProfileIdGeneratorProvider` keep provider tests override-friendly without using platform secure storage. Tests that need to bypass persistence entirely can still override `connectionProfileRepositoryProvider` directly.

`ConnectionProfilesController` is an `AsyncNotifier` that loads profiles through the repository provider, saves validated drafts, surfaces typed validation errors to the form, and refreshes state after save/delete.

`ConnectionProfilesScreen` provides the current add/list/delete UI. It collects host, port, username, auth method, and display name. For password authentication, the add-profile form also collects a password only inside the modal form, calls `credentialEnrollmentProvider.enrollPassword` before saving, and saves only the returned opaque `credentialReference` on the `ConnectionProfileDraft`.

For private-key authentication, the add-profile form collects pasted PEM text and an optional passphrase only inside the modal form. It calls `privateKeyCredentialEnrollmentProvider.enrollPrivateKey` before saving and saves only the returned opaque private-key `credentialReference` on the `ConnectionProfileDraft`. The form does not add a file picker, filesystem path field, key generation, key list, public-key/fingerprint display, clipboard helper, or free-form credential reference input.

If password or private-key enrollment succeeds but the profile save fails, returns validation errors, or the form unmounts before the save completes, the form calls the matching credential cleanup method best-effort for the newly created reference and surfaces only sanitized UI errors. Password, private-key PEM, and private-key passphrase controllers are cleared before dispose, after successful save, after enrollment/save failures, during post-unmount cleanup, when switching away from the auth method that owns them, and when cancelling the form, so the saved profile list never displays secret values.

The add-profile bottom sheet disables barrier and drag dismissal. Cleanup paths capture the `CredentialEnrollmentService` before asynchronous enrollment/save work so post-unmount rollback does not read Riverpod providers after dispose.

Deleting a saved password-auth profile calls `deletePasswordCredential` best-effort for its `credentialReference` before deleting profile metadata. Deleting a saved private-key profile calls `deletePrivateKeyCredential` best-effort for its private-key reference, which also deletes the derived passphrase reference. Password cleanup and private-key cleanup remain separated by profile auth method.

Private-key profile creation enrolls pasted PEM/passphrase material into `SensitiveValueStore` and saves only the opaque private-key reference. A saved private-key profile is connectable: the active connection flow runs a no-secret host-key probe first and reads the key material only after that gate passes. See `feature-connection-flow.md` and `security-ssh-credential-boundaries.md`, "Private-key connection".

## How to use it

The app shell does not start on the profile screen directly. `lib/app.dart:59` sets `home: widget.home ?? const AuthenticatedAppEntry()` and wraps it in `AppPrivacyGate`:

```dart
home: widget.home ?? const AuthenticatedAppEntry(),
```

`AuthenticatedAppEntry` reaches the profile screen only after the mandatory biometric gate unlocks, building `ConnectionProfilesScreen(onConnected: _handleConnectionReady)`. The `home` parameter exists so tests can inject a different root.

Connection wiring is implemented in `active_connection_provider.dart`: it reads the selected `ConnectionProfile` values, resolves any credential reference through `SshCredentialProvider`, and passes normalized host, port, username, and auth options into `SshConnectionLifecycle`.

## Constraints and gotchas

- The in-memory repository still exists for state/UI tests and simple wiring. Production durable wiring should use the secure-storage repository boundary, not plain files or shared preferences.
- Do not store connection profiles in `shared_preferences`; hostnames, usernames, credential references, and display names can reveal sensitive local environment metadata.
- Production profile metadata uses `FlutterSecureStorageClient` through `connectionProfileStorageClientProvider`; tests should override that provider with a fake `SecureStorageClient` when verifying reload behavior.
- Stored profile documents intentionally contain metadata only. Credential references may be persisted, but secret values must remain behind `SensitiveValueStore`.
- A credential reference is not a secret value. Passwords, private keys, and passphrases still belong behind `SensitiveValueStore` and secure-storage adapters.
- Password profile creation requires a non-blank password. Blank passwords are rejected before credential enrollment.
- The profile form must not expose free-form credential reference input; password references come only from `CredentialEnrollmentService`, and private-key references come only from `PrivateKeyCredentialEnrollmentService`.
- If password or private-key enrollment succeeds but profile save does not, credential deletion is best-effort cleanup. The same best-effort cleanup runs when a saved password or private-key profile is deleted. Callers must not rely on UI rollback as the only lifecycle cleanup mechanism.
- Private-key profile deletion must not call password credential deletion; it must call private-key cleanup for the private-key reference and its derived passphrase reference.
- Private-key profile creation does make the profile connectable. The connect action is enabled once the profile carries a non-empty `credentialReference`, which a saved private-key profile always does; `authMethod` only selects the pending label shown when that reference is absent.
- Saving a profile accepts valid local or public IP addresses and DNS hostnames. It rejects URI-shaped or malformed hosts; saving never resolves a name or opens an SSH socket. Runtime connection still goes through the SSH target resolver and `SshConnectionLifecycle`.
- Profiles without a credential reference remain saved metadata only and should not be treated as connectable.

## Related

- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [SSH Credential Boundaries](./security-ssh-credential-boundaries.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [Android Platform Baseline](./security-android-platform-baseline.md)
