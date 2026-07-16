# Dependency Inventory

Last reviewed: 2026-07-16

## Scope

This inventory records the current direct dependencies from `pubspec.yaml`, their intended purpose, and runtime network or security notes relevant to the TeleMux SSH-only destination baseline.

## Confirmed facts

- The package is named `telemux`.
- Publishing is disabled with `publish_to: 'none'`.
- The source version is set in `pubspec.yaml`; final release evidence must record
  the exact built version code and artifact hash rather than relying on this
  inventory.
- The Dart SDK constraint is `>=3.12.0 <4.0.0`; the Flutter SDK constraint is `>=3.44.0`.
- Every direct runtime dependency version is pinned to an exact version in
  `pubspec.yaml`; none is declared as a range. The dev dependencies
  `fake_async: ^1.3.1` and `flutter_launcher_icons: ^0.14.4` remain caret ranges
  (resolved: `1.3.3` and `0.14.4`). `pubspec.lock` resolves them, so the built
  artifact is reproducible from the lockfile, but a lock refresh could move
  either within its range without a `pubspec.yaml` change.
- A `pubspec.lock` file is present and pins the resolved transitive dependency graph.
- No forbidden dependency classes were added to the current TeleMux `pubspec.yaml`.
- The current TeleMux `pubspec.yaml` does not include runtime font loaders, URL-opening helpers, notification libraries, connectivity status helpers, image-transfer packages, foreground/background task packages, advertising SDKs, analytics SDKs, telemetry SDKs, crash-reporting SDKs, or remote-config SDKs.
- No dependency is present *for* cryptographic key generation. `cryptography`
  is present as an AES-GCM primitive only; the baseline calls no key-generation
  API from it, and key/entropy material comes from `Random.secure()`.
- Historical debug and release APK scans exist for the earlier permission
  baseline. They must be repeated for the final continuity/authentication
  artifact before they are treated as release evidence.

## Runtime dependencies

| Dependency | Version | Purpose | Runtime network / security notes |
| --- | --- | --- | --- |
| `flutter` | SDK | Flutter framework for the application UI and platform integration. | Framework use alone does not authorize external network access. Android platform permissions and generated artifacts require continued review; current debug/release static evidence does not replace runtime packet capture. |
| `flutter_riverpod` | `3.1.0` | State management baseline. | No intended runtime network behavior. State must not expose secrets or terminal contents through logs or debug surfaces. |
| `dartssh2` | `2.18.0` | SSH client library for explicit user-initiated SSH connections. | Network-capable dependency. `lib/services/ssh/ssh_connection_lifecycle.dart` resolves only the selected IP or hostname before socket creation and requires mandatory host-key verification. It does not authorize a non-SSH destination or background target. The exec adapter at `lib/services/ssh/dartssh2_exec_client.dart` accepts only an already-authenticated `SSHClient`. |
| `flutter_secure_storage` | `10.0.0` | Platform-backed storage for SSH keys, passwords, passphrases, host-key pin documents, and other sensitive values. | Security-sensitive dependency. `lib/services/security/flutter_secure_storage_adapter.dart` wraps it behind narrow read/write/delete ports with explicit Android options. Password enrollment and storage-only private-key enrollment write through this boundary. Real-device storage behavior still requires verification. |
| `cryptography` | `2.9.0` | AES-GCM-256 sealing of sensitive values before they reach platform-backed storage. | Security-sensitive dependency and the only Dart crypto primitive in the baseline. Used solely by `lib/services/security/secret_envelope_codec.dart`, which builds `AesGcm.with256bits()` and seals with a caller-supplied 32-byte DEK; the envelope prefix is bound as GCM AAD. It is a pure-Dart primitive library with no intended runtime network behavior. It is **not** a key-generation convenience library: key material is supplied by the caller, and entropy comes from `Random.secure()`. Transitive-graph review at the resolved version is still owed. |
| `xterm` | `4.0.0` | Terminal emulation and rendering for the Live streaming terminal. | Network-adjacent by role but not by behavior: it parses and renders bytes handed to it by the SSH layer and opens no transport of its own. Reviewed in the `2026-07-06 xterm 4.0.0 dependency audit` (verdict PASS): a grep over the resolved library tree found no `dart:io`, no `package:http`/`dio`, no `MethodChannel`, and no `dart:ffi`; no telemetry; no OSC 52 (clipboard) or OSC 8 (hyperlink) handler; and no runtime `print`/`debugPrint` of terminal content. The only clipboard access is user-initiated and device-local. Its transitive `zmodem 0.0.6` is a bring-your-own-io protocol codec that opens no sockets and is not wired to any transport here. Terminal contents must not be persisted or logged through this dependency. |
| _(none — biometrics)_ | — | The mandatory biometric root-access boundary has **no Dart dependency**. The public `local_auth` plugin was removed (see the superseded review below); the gate is native Kotlin over the existing `com.badggit.telemux/biometric_key` platform channel. | See the Android dependency row below. |
| `shared_preferences` | `2.5.4` | Candidate storage for non-secret app settings only. | Must never store SSH private keys, passwords, passphrases, terminal contents, pasted text, sensitive paths, tmux output, connection profiles, or sensitive connection metadata. Current connection profile metadata uses the secure-storage repository boundary instead. |

## Android runtime dependencies (Gradle)

Declared directly in `android/app/build.gradle.kts`, not through pub.

| Dependency | Version | Purpose | Runtime network / security notes |
| --- | --- | --- | --- |
| `androidx.biometric:biometric` | `1.1.0` | The Class 3 (STRONG) `BiometricPrompt` behind the app lock and the credential KEK. | Was previously pulled in transitively by `local_auth_android`; now declared directly. Same AndroidX artifact and the same reviewed properties: a local system prompt only, no network client, telemetry, analytics, service, receiver, provider, or boot behavior. It contributes the deprecated `android.permission.USE_FINGERPRINT`, which the app manifest removes. It requires a `FragmentActivity`, so `MainActivity` extends `FlutterFragmentActivity` and the app themes keep AppCompat parents. |
| `junit:junit` | `4.13.2` | **Test-only** (`testImplementation`) — covers `BiometricPromptCoordinator`. | Not packaged into any APK. |

## Local authentication dependency review — 2026-07-12 (SUPERSEDED)

> **Superseded — historical evidence only.** The `local_auth` package graph
> reviewed in this section was **removed** from TeleMux. It is retained because it
> records why the plugin was rejected, not because it describes current
> dependencies: `local_auth`'s `biometricOnly: true` expanded to
> `BIOMETRIC_WEAK | BIOMETRIC_STRONG`, so a Class 2 biometric could unlock the
> app. The replacement is a native `BiometricPrompt` with
> `setAllowedAuthenticators(BIOMETRIC_STRONG)` bound to a `CryptoObject` — see
> the Android runtime dependency table above and
> [`../wiki/security-android-platform-baseline.md`](../wiki/security-android-platform-baseline.md).
> None of the packages named below (`local_auth`, `local_auth_android`,
> `local_auth_platform_interface`, `local_auth_darwin`, `local_auth_windows`, plus
> the then-transitive `flutter_plugin_android_lifecycle` and `intl`) are in
> `pubspec.lock` any more. The Dart/Flutter SDK floors this section derives from
> `local_auth_android` are no longer sourced from it.

### Review method and SDK floor

`flutter pub get` resolved the exact direct dependency `local_auth 3.0.2` and the versions below. The reviewed package sources are in the local Pub cache; their production Dart, Android manifest, Gradle, Java, and Kotlin files were searched for HTTP clients, URL connections, analytics, telemetry, Firebase, Sentry, and Android component declarations. Example applications and test-only sources were excluded from the runtime assessment.

The public package declares Dart `^3.10.0` and Flutter `>=3.38.0`, but the resolved endorsed Android implementation is stricter: `local_auth_android 2.0.9` declares Dart `^3.12.0`, Flutter `>=3.44.0`, and Android `minSdk 24`. TeleMux therefore declares the compatible Dart `>=3.12.0 <4.0.0` and Flutter `>=3.44.0` floors. The supported build environment is Flutter `3.44.4` / Dart `3.12.2` with the existing Flutter Android minimum SDK of 24, so this lockfile is supported. Dependency resolution must be repeated and this review refreshed when changing either the SDK or the locked plugin versions.

### Reviewed package graph

| Package | Locked version / relation | Publisher or author | License | Runtime and manifest review |
| --- | --- | --- | --- | --- |
| `local_auth` | `3.0.2` / direct | Flutter Authors | BSD-3-Clause | Federated public Dart API only. It selects the endorsed platform package; no HTTP, telemetry, analytics, storage, or Android manifest contribution is present in this package. |
| `local_auth_android` | `2.0.9` / transitive, endorsed Android implementation | Flutter Authors | BSD-3-Clause | Uses AndroidX `BiometricPrompt`, `BiometricManager`, `FragmentActivity`, and Flutter lifecycle callbacks through a local Flutter platform channel. No network client, telemetry, analytics, service, receiver, provider, or boot behavior was found. Its own manifest contributes only `android.permission.USE_BIOMETRIC`; TeleMux declares that permission explicitly and adds no other permission for this feature. Generated platform-channel errors can contain platform detail, so the planned Dart adapter must map exceptions to typed, sanitized outcomes. |
| `local_auth_platform_interface` | `1.1.0` / transitive | Flutter Authors | BSD-3-Clause | API types and platform-interface registration only; no Android artifact, network, telemetry, or manifest contribution. |
| `flutter_plugin_android_lifecycle` | `2.0.35` / transitive via `local_auth_android` | Flutter Authors | BSD-3-Clause | Thin lifecycle adapter used by the Android plugin. Its Android manifest is empty and the plugin attachment is a no-op; no network, telemetry, or Android component contribution was found. |
| `intl` | `0.20.3` / transitive via `local_auth_android` | Dart project authors | BSD-3-Clause | Used by the Android plugin for localized authentication prompt messages. The dependency path imports `package:intl/intl.dart`, not its optional HTTP date-symbol loader; TeleMux must not introduce that loader. No manifest or Android component contribution was found. |
| `local_auth_darwin` | `2.0.3` / transitive federated implementation | Flutter Authors | BSD-3-Clause | Required by the federated package graph but not packaged into the Android target. No Android artifact or Android runtime behavior. |
| `local_auth_windows` | `2.0.1` / transitive federated implementation | Flutter Authors | BSD-3-Clause | Required by the federated package graph but not packaged into the Android target. No Android artifact or Android runtime behavior. |

`local_auth_android 2.0.9` declares the following AndroidX artifacts: `androidx.core:core:1.18.0`, `androidx.biometric:biometric:1.1.0`, and `androidx.fragment:fragment:1.8.9`. They provide Android framework compatibility and the local system prompt; they do not declare TeleMux application components. `androidx.biometric` also contributes deprecated `android.permission.USE_FINGERPRINT`; the app manifest removes that contribution. Current source separately declares `INTERNET`, `USE_BIOMETRIC`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, and `POST_NOTIFICATIONS`; the final merged-artifact permission dump is still required. The implementation requires a `FragmentActivity`, so `MainActivity` extends `FlutterFragmentActivity` and the app themes use AppCompat parents. Screenshots and Recents previews are intentionally permitted by product decision and can expose unlocked screen data; this does not affect network behavior.

## Development dependencies

| Dependency | Version | Purpose | Runtime network / security notes |
| --- | --- | --- | --- |
| `flutter_test` | SDK | Flutter test framework. | Development/test-only dependency. Does not belong in production runtime behavior. |
| `fake_async` | `^1.3.1` (resolved `1.3.3`) | Virtual clock for deterministic timing in tests. | Development/test-only. Pure Dart, no I/O; reviewed alongside `xterm` in the `2026-07-06 xterm 4.0.0 dependency audit`. Not packaged into any APK. Declared as a caret range rather than an exact pin. |
| `flutter_launcher_icons` | `^0.14.4` (resolved `0.14.4`) | Build-time generation of the Android launcher icon from `assets/icon/` art. | Development-only, run on demand via `dart run flutter_launcher_icons`. It generates image assets at author time and contributes no runtime code, permission, or network behavior to the app. Declared as a caret range rather than an exact pin. Its transitive graph has not been reviewed to the depth of the runtime dependencies; it is out of the runtime trust boundary but inside the build trust boundary. |
| `flutter_lints` | `6.0.0` | Lint baseline included by `analysis_options.yaml`. | Development-only. The analyzer config enables strict casts, strict inference, and strict raw types. |

## Explicitly not present

The current baseline does not include these dependency classes:

- runtime font loaders;
- URL-opening packages;
- notification packages;
- connectivity status packages;
- foreground/background task packages;
- image picker, image conversion, or image compression packages;
- analytics, telemetry, advertising, crash-reporting, remote-config, or update-check SDKs;
- packages added for cryptographic key generation (see the `cryptography` note
  under "Confirmed facts": it is used as an AES-GCM primitive only).

## Assumptions / pending verification

- The local-auth package family was reviewed above and has since been **removed**; that review is retained as historical evidence only. Other transitive dependencies remain subject to their existing feature-specific reviews.
- The native Class 3 gate's OS-level guarantees are **not covered by any test** and remain owed on a real device/emulator across API 28-29 and a modern level: that the prompt refuses a weak-only (Class 2) enrolment, that the gate key self-heals after a new fingerprint enrolment, and that lockout vs permanent lockout surface distinctly. Green Kotlin/Dart suites do not speak to these — see [`terminal-continuity-auth-verification.md`](./terminal-continuity-auth-verification.md).
- `dartssh2` runtime behavior must still be reviewed in end-to-end SSH/tmux tests and real-device/runtime evidence.
- `dartssh2 2.18.0` exec stdin and EOF behavior was checked from local package sources for the minimal exec adapter. End-to-end SSH/tmux runtime verification remains pending.
- Private-key SSH connection is implemented as a two-socket flow: a first socket carries no secret material and gates on host-key trust, then a second, credentialed socket re-verifies the same host key before authenticating. The accepted residual risk is the TOCTOU gap between the two sockets. See [`../wiki/security-ssh-credential-boundaries.md`](../wiki/security-ssh-credential-boundaries.md). Real-device runtime evidence for this path is still pending.
- `flutter_secure_storage` Android behavior must be verified on-device before release evidence can claim durable secret persistence safety.
- Release signing evidence is still pending.
- Runtime packet capture evidence is still pending.
- `shared_preferences` use must be reviewed if non-secret settings persistence is implemented.
- `cryptography 2.9.0` is inventoried here from its call site and declared version; a
  source-level transitive-graph review at the resolved version, comparable to the
  `xterm` audit, has not been recorded.
- The `xterm` audit covers the resolved `4.0.0` tree from local package sources.
  Its findings must be re-established if the lock moves.
- The caret ranges on `fake_async` and `flutter_launcher_icons` are not exact
  pins. Whether they should be pinned to match the rest of the direct
  dependencies is an open decision for the owner; it is not recorded here as
  done.
- Dependency review evidence must be refreshed after every dependency addition or version change.

## Continuity/authentication dependency boundary — 2026-07-13

No plugin was added for notifications, background execution, analytics, or
terminal scrolling. The foreground service is a small native Android component
behind a typed Flutter platform channel. The system authentication boundary is
likewise native (`BiometricGate.kt`) behind a typed channel and adds **no** Dart
plugin. The root prompt is mandatory at cold start and after a true hidden/paused
return; no non-secret preference enables an opt-out. Only a **Class 3 (STRONG)**
biometric is accepted: the prompt sets
`setAllowedAuthenticators(BIOMETRIC_STRONG)` and is bound to a `CryptoObject`
whose `doFinal` must succeed on a key requiring `AUTH_BIOMETRIC_STRONG`, so a
Class 2 (weak) biometric cannot unlock the app even on API 28-29 where
`canAuthenticate` is advisory. A system device credential cannot unlock the app.
Biometric templates and credential values never enter Dart, and every channel
reply is a fixed literal string.

**Accepted consequence:** a device whose only enrolled biometric is Class 2 can
no longer unlock TeleMux; no fallback was added.

The lock fails closed for unavailable enrollment, cancellation, timeout,
lockout, and platform errors. While it is locked or a prompt is active, terminal
reopen, recovery, and remote resize operations remain deferred until a
successful root unlock. This is root access, not a per-pane flow. Screenshots
and Recents previews are intentionally allowed and may expose unlocked content;
users must avoid them in sensitive contexts.

The terminal resume descriptor is not stored in `shared_preferences`. Its
versioned, strict JSON document is held through the existing secure-storage
adapter and contains only the opaque profile reference, canonical tmux session
and pane ids, the fixed `livePane` mode, and an unfinished flag. It deliberately
excludes display labels, host/user/address data, terminal bytes, scrollback,
commands, and viewport geometry. Device and final-release verification remain
pending; this review is not a SOC2 compliance claim.
