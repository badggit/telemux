# TeleMux Baseline Architecture

Last reviewed: 2026-07-16

## Scope

This document records the current TeleMux baseline for architecture and security evidence. It describes what is implemented now, what is intentionally excluded from the baseline, and what still requires verification before release claims can be made.

## Confirmed facts

- TeleMux is a Flutter application targeting an Android-only product baseline.
- The repository currently contains Dart/Flutter source under `lib/` and tests under `test/`.
- The current Dart SDK constraint is `>=3.12.0 <4.0.0`; the Flutter SDK constraint is `>=3.44.0`.
- The current direct runtime dependencies are Flutter SDK, `cryptography`, `dartssh2`, `flutter_riverpod`, `flutter_secure_storage`, `shared_preferences`, and `xterm`. See [`../security/dependency-inventory.md`](../security/dependency-inventory.md) for the audit-grade inventory.
- The app entry point is `lib/main.dart`, which starts `TeleMuxApp` inside a Riverpod `ProviderScope`.
- The current UI shell in `lib/app.dart` sets `home:` to `AuthenticatedAppEntry` and wraps the whole tree in `AppPrivacyGate` through the `MaterialApp` builder. `ConnectionProfilesScreen` is no longer the home widget: it is the child that `AuthenticatedAppEntry` renders once root access is unlocked. The app therefore boots behind the mandatory biometric gate, not directly into the profile list.
- The current theme module is `lib/theme/app_theme.dart`.
- Current implemented security modules (the full contents of `lib/services/security/`) are:
  - `lib/services/security/flutter_secure_storage_adapter.dart`
  - `lib/services/security/ssh_target_resolver.dart`
  - `lib/services/security/host_key_trust_store.dart`
  - `lib/services/security/host_key_trust_codec.dart`
  - `lib/services/security/host_key_trust_repository.dart`
  - `lib/services/security/sensitive_value_store.dart`
  - `lib/services/security/redaction.dart`
  - `lib/services/security/secret_envelope_codec.dart`
  - `lib/services/security/biometric_dek_manager.dart`
  - `lib/services/security/biometric_gate_device_authentication.dart`
  - `lib/services/security/biometric_key_channel.dart`
  - `lib/services/security/biometric_bound_sensitive_value_store.dart`
  - `lib/services/security/device_authentication.dart`
  - `lib/services/security/terminal_resume_descriptor_codec.dart`
  - `lib/services/security/terminal_resume_repository.dart`
- Current implemented connection/profile modules are:
  - `lib/services/connections/connection_profile_codec.dart`
  - `lib/services/connections/connection_profile_repository.dart`
  - `lib/services/connections/connection_profile_validator.dart`
  - `lib/services/connections/secure_connection_profile_repository.dart`
  - `lib/providers/connection_profiles_provider.dart`
  - `lib/providers/credential_enrollment_provider.dart`
  - `lib/providers/active_connection_provider.dart`
  - `lib/widgets/ssh/host_key_approval_sheet.dart`
  - `lib/screens/connections/connection_profiles_screen.dart`
- Current implemented terminal and tmux helper modules (the full contents of `lib/services/terminal/` and the tmux helpers in `lib/services/tmux/`) are:
  - `lib/services/terminal/ansi_parser.dart`
  - `lib/services/terminal/tmux_pane_content_text_span.dart`
  - `lib/services/terminal/guarded_streaming_terminal.dart`
  - `lib/services/terminal/terminal_stream_bridge.dart`
  - `lib/services/terminal/streaming_input_encoder.dart`
  - `lib/services/terminal/compose_payload_filter.dart`
  - `lib/services/terminal/terminal_scroll_anchor.dart`
  - `lib/services/terminal/terminal_key_binding.dart`
  - `lib/services/terminal/adaptive_poll_interval.dart`
  - `lib/services/tmux/tmux_commands.dart`
  - `lib/services/tmux/tmux_key_input.dart`
  - `lib/services/tmux/tmux_key_sender.dart`
  - `lib/services/tmux/tmux_parser.dart`
  - `lib/services/tmux/tmux_workspace_service.dart`
  - `lib/services/tmux/tmux_viewport_lease.dart`
  - `lib/services/tmux/tmux_live_history_controller.dart`
  - `lib/services/tmux/tmux_terminal_input_sender.dart`
- Current implemented SSH/tmux paste execution boundary modules are:
  - `lib/services/ssh/ssh_exec_client.dart`
  - `lib/services/ssh/dartssh2_exec_client.dart`
  - `lib/services/ssh/ssh_connection_lifecycle.dart`
  - `lib/services/ssh/ssh_credentials.dart`
  - `lib/services/ssh/credential_reference_generator.dart`
  - `lib/services/tmux/tmux_paste_ssh_executor.dart`
- Current provider/UI modules include connection profile storage and editing, password credential enrollment, storage-only private-key enrollment, active connection state with host-key approval, tmux workspace navigation, ANSI pane capture rendering, special-key input, and manual paste.
- Current tests cover Android secure-storage adapter boundaries, SSH target input validation and resolution, host key trust behavior and persistence boundaries, secret redaction, ANSI parsing, ANSI pane capture rendering, tmux command generation, tmux output parsing, credential enrollment and provider boundaries, connection profile UI/state, active connection flow, tmux workspace UI/state, the fake-tested SSH connection lifecycle, and the fake-tested tmux paste SSH executor flow.
- The repository contains an Android-only Flutter platform scaffold under `android/`.
- Debug and release APK static evidence has been collected locally for permissions and exact forbidden-token scans. Release signing, Android real-device verification, runtime packet capture, and real SSH/tmux integration evidence remain pending.

## Current implemented modules

### Application shell and profile UI

The application shell opens `ConnectionProfilesScreen`. The profile UI can create, list, connect, open, and delete SSH connection profiles for user-entered IP addresses or DNS hostnames. Profile persistence is routed through a repository/codec boundary rather than direct widget storage.

Password-auth profiles enroll password values before saving and keep only opaque credential references in profile metadata. Private-key profiles enroll PEM and optional passphrase values and keep only an opaque private-key reference. Private-key connection is implemented: a no-secret host-key probe runs first, and PEM/passphrase material is read only after that gate passes, followed by a credentialed reconnect.

The profile UI can start the active connection flow for password-auth and private-key profiles alike, and can display a host-key approval sheet for first-use trust decisions. The UI does not directly instantiate SSH sockets or handle raw credential values.

### SSH target validation and resolution

`ssh_target_resolver.dart` accepts valid literal IP addresses and DNS hostnames,
including public addresses and FQDNs. It rejects empty, URI-shaped, and invalid
host input, then resolves hostnames before a connection attempt. DNS candidates
are tried in order only after socket connection failure; host-key and
authentication failures never fall through to another address.

### Host key trust

`host_key_trust_store.dart` stores in-memory host key pins and decides trust by **fingerprint, scoped to the canonical host and port**. The key type is recorded metadata and is never part of the decision, because one host key aliases across `ssh-rsa` / `rsa-sha2-256` / `rsa-sha2-512` with an identical fingerprint. It returns explicit decisions for first-use approval (no pins for the target), accepted matches (fingerprint matches any pin for the target), and mismatched keys (pins exist, no fingerprint match). `HostKeyTrustStore.canonicalizeHost` is the single canonicalisation shared by approval, verification, restore, and forget.

`host_key_trust_codec.dart` and `host_key_trust_repository.dart` define the fake-tested persistence boundary for host-key pins. The repository loads and saves a full `HostKeyTrustStore` through a storage port and maps read, write, delete, and invalid-data failures to sanitized exception strings. Loading is **restoration, not re-approval**: `HostKeyTrustStore.restore` never throws per record and lets the earlier record win a conflict, so a load cannot destroy a user's pins — while a read failure or an undecodable document still fails closed. `forgetHost({host, port})` is the explicit recovery path for a legitimately re-keyed target.

### Android secure storage

`flutter_secure_storage_adapter.dart` defines the narrow production adapter boundary for platform-backed storage. It exposes `FlutterSecureSensitiveValueStore` for credential values and `FlutterSecureHostKeyTrustStorage` for the host-key trust document. Both adapters use only read, write, and delete operations through a `SecureStorageClient`; they do not expose key enumeration or delete-all operations.

The adapter configures Android secure storage with RSA OAEP key wrapping, AES-GCM data encryption, migration on algorithm changes, biometric enforcement disabled, and reset-on-error disabled so storage corruption is surfaced instead of silently wiping TeleMux secrets.

### Redaction

`redaction.dart` contains a helper that leaves empty values empty, masks non-empty values of six or fewer characters, and truncates longer values to the first and last three characters with a middle redaction marker.

### Terminal and tmux workspace helpers

`ansi_parser.dart`, `tmux_pane_content_text_span.dart`, `tmux_commands.dart`, `tmux_key_input.dart`, `tmux_key_sender.dart`, `tmux_parser.dart`, and `tmux_workspace_service.dart` provide focused terminal and tmux logic covered by tests.

The workspace provider and screen can discover tmux sessions/windows/panes through an authenticated `SshExecClient`, select workspace nodes, capture the selected pane, render captured ANSI SGR styling through `TextSpan`, send reviewed named special keys, and route manual paste text through the stdin paste executor. Pane content and paste text are not persisted by the workspace state.

`tmux_commands.dart` also defines the stdin-oriented `TmuxPasteRequest` builder. The generated paste command contains tmux control data only, while pasted text is held separately as UTF-8 stdin bytes.

### SSH exec port

`ssh_exec_client.dart` defines the dependency boundary for one SSH exec command:

- `SshExecClient.execute(String command)` opens an abstract exec channel.
- `SshExecChannel.writeStdin(List<int> bytes)` writes bytes to remote stdin.
- `SshExecChannel.closeStdin()` closes or half-closes stdin for EOF.
- `SshExecChannel.wait({required Duration timeout})` returns `SshExecResult`.
- `SshExecChannel.cancel()` cancels the channel on failure or timeout.

This is a port only. It does not import `dartssh2`, create sockets, perform host-key verification, authenticate, or manage an SSH connection lifecycle.

### Dartssh2 exec adapter

`dartssh2_exec_client.dart` adapts an already-created `dartssh2` `SSHClient` to the `SshExecClient` port. It uses `SSHClient.execute(command)` to open an `SSHSession`, writes paste bytes to `SSHSession.stdin`, closes stdin to send EOF to the remote process, drains stdout/stderr as byte counts only, waits for `SSHSession.done`, and returns the session exit code through `SshExecResult`.

The adapter does not create sockets, resolve targets, verify host keys, authenticate, persist credentials, or log command output. Those responsibilities remain above this layer and must be completed before production SSH use.

### SSH connection lifecycle

`ssh_connection_lifecycle.dart` defines the connection orchestration boundary around `dartssh2`. It validates options, resolves the explicit SSH target before backend socket creation, opens the backend only with a resolved `InternetAddress`, requires host-key verification through `HostKeyTrustStore`, waits for authentication before returning `SshConnectionSession`, and exposes `DartSsh2ExecClient` only from an authenticated backend connection. It keys host-key trust to the normalized user-entered host and port.

The lifecycle returns sanitized `SshConnectionException` failures for invalid options, target rejection, connect failure, first-use host-key approval, host-key mismatch, authentication failure, and authentication timeout. It closes the backend connection on host-key, authentication, and authentication-timeout failures.

The production `DartSsh2ConnectionBackend` calls `SSHSocket.connect` with the validated address, constructs `SSHClient` with `onVerifyHostKey`, keeps `disableHostkeyVerification` false, leaves debug/trace callbacks unset, and defaults keep-alive to disabled unless a caller explicitly supplies a reviewed interval.

### SSH credentials and enrollment

`ssh_credentials.dart` defines credential references and `SshCredentialProvider`. Password references read the secret eagerly during `resolve()`, and the returned `SshPasswordAuthOptions` callback replays the already-materialized value. The read is deliberately not deferred: the decorated secret store can raise a biometric prompt, and deferring would fire that prompt mid-handshake. A missing or empty secret therefore surfaces as `SshCredentialException(missingSecret)` from `resolve()` rather than from the callback. Private-key references read PEM and optional passphrase values through `SensitiveValueStore`, parse key pairs through an injectable parser, and return `SshKeyPairAuthOptions`.

Credential failures use sanitized `SshCredentialException` kinds for invalid references, missing secrets, storage read failures, invalid private keys, and empty parsed key-pair lists. `FlutterSecureSensitiveValueStore` is the inner platform adapter, not the production boundary: production resolves `sensitiveValueStoreProvider` to `BiometricBoundSensitiveValueStore` wrapping it.

Password credential enrollment is implemented through the Riverpod-facing enrollment service. It writes password values only through `SensitiveValueStore`, returns opaque credential references, and exposes delete cleanup for profile rollback/deletion.

Private-key enrollment validates PEM/passphrase state, writes PEM and optional passphrase values only through `SensitiveValueStore`, and returns an opaque private-key reference. Connecting with that reference is implemented: see "Active connection flow" below for the two-socket probe-then-reconnect gate that reads the material only after host-key trust is established.

### Active connection flow

`active_connection_provider.dart` coordinates saved profiles, basic option validation, SSH target resolution, credential resolution, host-key trust loading, and `SshConnectionLifecycle` handoff. It resolves the explicit SSH target before credential resolution and routes private-key profiles through a two-socket flow: a no-secret host-key probe runs first, and PEM/passphrase material is read only after that gate passes, followed by a credentialed reconnect. See `docs/wiki/security-ssh-credential-boundaries.md`, "Private-key connection".

The active connection state exposes only a usable `SshExecClient` after a session is authenticated. First-use host-key approval is represented by a typed `HostKeyApprovalRequest`; the UI approval sheet passes the exact request back to the controller before trust is persisted and reconnect is attempted.

### Tmux paste SSH executor

`tmux_paste_ssh_executor.dart` executes `TmuxPasteRequest` through the abstract SSH exec port. The fake-tested order is:

1. execute `request.command`;
2. write `request.stdinBytes`;
3. close stdin;
4. wait for completion while passing the timeout into the channel and also enforcing an executor-boundary timeout;
5. return sanitized metadata for successful exits.

The executor cancels the channel on write failure, stdin-close failure, wait timeout, never-completing wait futures, and generic wait failure. It returns or throws only sanitized metadata: exit code, byte counts, bracketed paste state, and failure kind. It must not expose pasted text, reversible encodings, full command strings, tmux target names, buffer names, stdout/stderr content, or SSH connection metadata through logs, exception strings, reports, or persistent storage.

The executor and connection lifecycle are fake-tested, and the workspace UI now routes manual paste through this stdin-oriented path after an authenticated active connection supplies an `SshExecClient`. Real SSH/tmux runtime verification and Android runtime evidence remain pending.

### Live continuity foreground service

`lib/services/platform/terminal_foreground_service.dart` defines a narrow port (`permissionStatus`, `start`, `stop`) implemented by `method_channel_terminal_foreground_service.dart` over a typed Flutter platform channel. No notification or background-task plugin was added; the service is a small native Android component.

The service exists only while its Live route is active and delivers a single local notification whose sole purpose is Live continuity: it keeps eligible PTY/xterm state alive across Home, app switch, and screen lock. The manifest declares `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, and `POST_NOTIFICATIONS` for this capability, and the service is not exported. When notification permission is denied, the app falls back to foreground-only cleanup rather than continuing in the background.

The notification must carry only fixed generic text — never terminal output, profile, host, pane, command values, or test markers. This is a local, user-visible continuity indicator, not a notification feature: it is not remote, not server-pushed, and carries no content. AVD and real-device verification of service lifetime and notification content remain pending — see [`../security/terminal-continuity-auth-verification.md`](../security/terminal-continuity-auth-verification.md).

### Settings storage

`lib/services/settings/terminal_settings_repository.dart` and `lib/services/settings/app_theme_repository.dart` implement the non-secret settings persistence boundary, each behind a store/repository port with an in-memory implementation for tests and a `shared_preferences` implementation for production. Keys are versioned `static const` strings (`telemux.terminal.engine.v1`, `telemux.app.theme_variant.v1`, ...) and enums persist by an explicit `storageValue`, never by index or name. An unknown or corrupt stored value degrades to a default through `fromStorageValue` rather than throwing — the opposite of the fail-closed rule that governs credential and host-key storage, because a settings value is not security state.

## Excluded baseline surfaces

The following surfaces are not part of the current TeleMux baseline:

- iOS, macOS, Linux, Windows, web, or desktop product support;
- cloud relay, pairing server, TeleMux daemon, telemetry service, analytics service, crash-reporting service, remote config, or update check;
- deep links;
- remote, server-pushed, or content-bearing notifications; notification rules; and any notification beyond the single local Live-continuity foreground-service notification described below;
- background initiation of SSH connections or any non-SSH destination;
- file-transfer browser or terminal image transfer;
- collection or storage of biometric material;
- external source-code links from the app;
- runtime font selection or runtime font downloading;
- runtime image, script, CSS, metadata, or hosted asset downloads;
- production terminal scrollback persistence;
- storage of SSH private keys, passwords, or passphrases outside platform-backed secure storage.

## Assumptions / pending verification

- Android-only is the product baseline, and the current Android scaffold is intentionally minimal. Real-device Android verification is still pending.
- `dartssh2` is expected to be the SSH implementation. A fake-tested connection lifecycle and production backend exist, but end-to-end runtime verification against a real SSH/tmux target remains pending.
- `dartssh2 2.18.0` exec stdin and EOF behavior was checked from local package sources for the minimal exec adapter. End-to-end SSH/tmux runtime verification remains pending.
- Android manifest review has started. The current main manifest has launcher activity exposure, `INTERNET` for explicit DNS-and-SSH connections, a non-exported foreground service for visible Live continuity, and biometric/notification permissions for local privacy and notification control. It has no deep links, backup is disabled, and data extraction rules exclude all app data.
- Debug and release APK builds have succeeded in the local build environment, and static permission/forbidden-token evidence has been collected for both variants. This evidence does not prove that runtime traffic remains limited to the explicit DNS-and-SSH connection path.
- `flutter_secure_storage` backs the storage adapter boundary and credential enrollment writes through `SensitiveValueStore`, but real-device secure-storage verification is pending.
- `shared_preferences` is limited to non-secret settings. The policy is now implemented by `terminal_settings_repository.dart` and `app_theme_repository.dart` behind store/repository ports, using versioned `...v1` keys and explicit enum `storageValue` strings. No secret, credential, host, profile, pane, command, or terminal content is written through this path; the terminal resume descriptor deliberately uses secure storage instead. Real-device verification of this boundary remains pending.
- Host key trust uses an in-memory runtime store plus a fake-tested repository boundary and an Android secure-storage adapter boundary. UI first-use approval is implemented, but real-device persistence verification remains pending.
- Release signing is not configured.
- Runtime packet capture proving the explicit DNS-and-SSH destination policy is still pending.
- Real SSH/tmux runtime verification is still pending.
- Private-key SSH connection is implemented as a two-socket flow: a no-secret host-key probe gates the read of PEM/passphrase material, then a credentialed reconnect re-verifies the same host key. The accepted residual risk is the TOCTOU gap between the two sockets. Real-device runtime evidence for this path is still pending.
- Release evidence cannot be complete until runtime tests, release signing evidence, real-device secure-storage evidence, packet-capture evidence, and transitive dependency review evidence exist.
- No SOC2 compliance claim is made by this baseline document. The document is evidence-oriented support for future control and verification work only.
