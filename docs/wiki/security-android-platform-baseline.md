# Android Platform Baseline

## Overview

TeleMux now has an Android-only Flutter platform scaffold. The scaffold is intentionally narrow: it exists to run the explicit SSH-only tmux client, expose only the launcher activity, keep Android backup disabled, and provide platform-backed storage adapters for host-key pins and SSH credential secrets.

## Where it lives

- `.metadata` records the Flutter project as an app with Android enabled.
- `android/app/src/main/AndroidManifest.xml` defines the main Android manifest.
- `android/app/src/main/res/xml/data_extraction_rules.xml` excludes all app data from cloud backup and device transfer. It enumerates all nine backup domains explicitly under *each* of `<cloud-backup>` and `<device-transfer>`, because a manifest exclude matches by exact canonical-path equality and each domain is traversed from its own starting point — one rule cannot cover another domain. See "Backup and Device Transfer" below.
- `android/app/build.gradle.kts` sets `applicationId` and `namespace` to `com.badggit.telemux` and pins `minSdk = 30` explicitly rather than tracking Flutter's lower default baseline.
- `android/app/src/main/kotlin/com/badggit/telemux/MainActivity.kt` hosts the
  narrow foreground-service Method/Event channels, dispatches the
  `gateEnrollment` / `authenticateGate` branches of the biometric channel, and
  uses `FlutterFragmentActivity`, which the native `BiometricPrompt` requires.
- `android/app/src/main/kotlin/com/badggit/telemux/BiometricGate.kt` implements
  the Class 3 (STRONG) app-lock prompt over a dedicated Keystore gate key.
- `android/app/src/main/kotlin/com/badggit/telemux/BiometricPromptCoordinator.kt`
  serialises every biometric prompt through one liveness-reclaimed slot.
- `android/app/src/test/kotlin/com/badggit/telemux/BiometricPromptCoordinatorTest.kt`
  covers the slot semantics.
- `lib/services/security/biometric_gate_device_authentication.dart` is the Dart
  adapter over that channel.
- `android/app/src/main/kotlin/com/badggit/telemux/TerminalForegroundService.kt`
  implements the non-exported Live-terminal foreground service.
- `lib/services/security/flutter_secure_storage_adapter.dart` defines the secure-storage adapter boundary.
- `test/services/security/flutter_secure_storage_adapter_test.dart` covers the adapter boundary and Android option constants.

## Current Manifest Posture

The main manifest currently has:

- `android.permission.INTERNET` for explicit SSH sockets only;
- `android.permission.USE_BIOMETRIC` for the local Android authentication
  prompt;
- `android.permission.FOREGROUND_SERVICE`,
  `android.permission.FOREGROUND_SERVICE_SPECIAL_USE`, and
  `android.permission.POST_NOTIFICATIONS` for a visible, user-controlled Live
  terminal foreground service;
- one exported launcher activity;
- one non-exported `TerminalForegroundService` using the Android special-use
  foreground-service type and a declared special-use subtype;
- a manifest merger rule that removes the AndroidX ProfileInstaller receiver from the merged app manifest;
- one `<queries>` package-visibility block declaring a `PROCESS_TEXT` /
  `text/plain` intent — Flutter's default template entry, used by the engine's
  `io.flutter.plugin.text.ProcessTextPlugin` to populate the text-selection
  toolbar. It is a *visibility* declaration, not a permission: it lets TeleMux
  enumerate which installed apps handle `ACTION_PROCESS_TEXT` on Android 11+,
  where package queries are filtered by default. It grants no access to those
  apps' data, starts nothing on its own, and sends no text anywhere without an
  explicit user selection-toolbar action. What it does expose is the set of
  installed `PROCESS_TEXT` handlers to TeleMux's own process — a fingerprintable
  signal, and the reason this block is worth naming rather than leaving implicit;
- no deep links;
- no camera or media permissions;
- no boot receiver;
- `android:allowBackup="false"`;
- `android:fullBackupContent="false"`;
- `android:dataExtractionRules="@xml/data_extraction_rules"`;
- `android:usesCleartextTraffic="false"`.

The `INTERNET` permission is broad at the Android layer. TeleMux relies on app-level SSH target resolution and `SshConnectionLifecycle` enforcement to restrict actual socket use to DNS lookup and SSH for an explicit user-selected target.

The current debug APK merged manifest adds an app-scoped `com.badggit.telemux.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` and a non-exported AndroidX Startup provider. The AndroidX ProfileInstaller receiver is removed because it is not part of the TeleMux product baseline.

`USE_FINGERPRINT` is explicitly removed from the merged manifest. TeleMux never
receives biometric templates or device-credential values.

## Backup and Device Transfer

**`android:allowBackup="false"` (`AndroidManifest.xml:14`) is the control that
actually holds today.** It blocks Google Drive cloud backup. It does **not**
reliably block Android 12+ device-to-device (D2D) transfer: per
[developer.android.com](https://developer.android.com/about/versions/12/backup-restore),
"On devices from some device manufacturers, specifying `android:allowBackup="false"`
does disable backups to Google Drive, but doesn't disable D2D transfers for the
app."

**The `data_extraction_rules.xml` exclude rules cover every domain, and the
file's shape is dictated by how the platform matches them.** Per AOSP
`BackupAgent.java`, manifest excludes match by exact canonical-path equality
(`manifestExcludesContainFilePath` → `excludePath.equals(filePath)`), and each
domain is traversed by its own `fullBackupFileTree` starting from its own path.
That is why a single `<exclude domain="root" path="."/>` is *not* enough: it
inserts only the app data root into the exclude set, while the `file`,
`database`, and `sharedpref` traversals start at `.../files`, `.../databases`,
and `.../shared_prefs`, never compare equal to that entry, and would never be
pruned. The file therefore enumerates all nine domains — `root`, `file`,
`database`, `sharedpref`, `external`, `device_root`, `device_file`,
`device_database`, `device_sharedpref` — under **each** of `<cloud-backup>` and
`<device-transfer>`. `path="."` canonicalizes to the domain directory itself,
the first node of that domain's traversal, cutting it off entirely. An unknown
domain is silently discarded by the parser, so naming every domain the parser
accepts costs nothing and leaves no traversal open.

**Residual risk, stated at its real size.** The exclude rules are one layer, and
the impact of any gap is capped rather than zero. TeleMux secrets are persisted
as ciphertext wrapped under AndroidKeyStore-bound keys (see "Secure Storage"),
and Android Keystore key material is
[non-exportable](https://developer.android.com/privacy-and-security/keystore) —
"key material never enters the application process", and hardware-bound key
material "is never exposed outside of secure hardware". The wrapping keys do not
themselves transfer, so any blob that reaches a destination device is not
decryptable there. Secure-storage key *names* are additionally required to be
opaque (see "Update — 2026-07-03"). The exclude rules and the KeyStore binding
are independent layers: the rules are load-bearing for defense in depth against
the D2D path that `allowBackup="false"` does not reliably close, and the KeyStore
binding is what keeps a hypothetical rule failure from becoming real exposure.

## The app-lock gate is Class 3 (STRONG) only

The app lock is a **native** `BiometricPrompt` reached over the
`com.badggit.telemux/biometric_key` platform channel (`BiometricGate.kt`,
dispatched from `MainActivity.kt`; the Dart side is
`BiometricGateDeviceAuthentication`). There is no Dart authentication plugin.

- **`setAllowedAuthenticators(BIOMETRIC_STRONG)`** (`BiometricGate.kt:147`) —
  Class 2 (weak) biometrics are refused. The prompt is biometric-only; the
  Android system device credential cannot unlock TeleMux. This is a *prompt-side*
  request: it is what keeps the credential fallback off the prompt, and the
  framework filters by strength on every supported level. It is not by itself the
  class guarantee — see below.
- **Bound to a `CryptoObject`** over a dedicated gate key
  (`telemux.biometric.gate.v1`), created with `setUserAuthenticationRequired(true)`
  and `setInvalidatedByBiometricEnrollment(true)`. The authentication constraint
  is **unconditional**: `setUserAuthenticationParameters(0, AUTH_BIOMETRIC_STRONG)`
  (`BiometricGate.kt:206`) binds the key to Class 3 explicitly, with a `0`-second
  timeout, i.e. an operation-based (auth-per-use) key. There is no SDK branch:
  that API was added in API 30 and `minSdk = 30`, so it is always available.
- **The same binding protects the credential KEK.** `telemux.biometric.kek.v1`
  (`BiometricKeyStore.kt:241`), which wraps saved SSH passwords, is created with
  the identical `setUserAuthenticationRequired(true)`,
  `setInvalidatedByBiometricEnrollment(true)`, and
  `setUserAuthenticationParameters(0, AUTH_BIOMETRIC_STRONG)` spec. Both keys —
  the gate liveness token and the key that actually protects secrets — are
  Class-3-bound on every supported level; the two differ only in invalidation
  policy (see below), never in the class binding.
- **A real `doFinal` runs on the cipher returned in the authentication result** —
  not on a locally rebuilt cipher. This remains the load-bearing part: it is what
  turns "the prompt reported success" into "the OS actually released a
  Keystore-backed key". `canAuthenticate(BIOMETRIC_STRONG)` drives UI copy alone
  and is not an enforcement point; without the `doFinal` there is no Class-3
  guarantee, only a callback's word for it.

**Where the Class 3 guarantee comes from.** Two independent bases, and the app
sets only one of them.

The first is TeleMux's own binding: `setUserAuthenticationParameters(0,
AUTH_BIOMETRIC_STRONG)` is applied to both keys on every supported level, so the
Keystore rejects a class mismatch on its own terms rather than by implication.

The second is the platform's Keystore-release rule, which the app does not
configure and cannot weaken. A Class 2 (Weak) biometric may drive a
`BiometricPrompt` but may never release an auth-bound Keystore key — neither a
time-based nor an operation-based one. The Android 10 (API 29) CDD §7.3.10
states: "To allow access to keystore keys to third-party applications, device
implementations: [C-0-2] MUST meet the requirements for Strong as defined in this
document." AOSP's biometric-class reference carries the same rule as a table
(Class 2: Keystore time-based key — No; Keystore operation-based key — No), and
AndroidX states flatly that "crypto-based authentication is not supported for
Class 2 (Weak) biometrics". This rule holds across the whole supported range,
which starts at API 30.

**The `doFinal` remains load-bearing regardless.** Neither basis is reached by a
success callback: both are enforced at the moment the OS is asked to release the
key and perform an operation with it. The binding and the platform rule describe
*why* a weak authentication cannot produce a usable key; the `doFinal` is *where*
that refusal actually surfaces to TeleMux. Removing it would leave the app
trusting the prompt's word, with both bases intact and neither consulted.

**Two keys, two invalidation policies — deliberately different.** The gate key
protects no data; it is a liveness token. It therefore **self-heals**: a
`KeyPermanentlyInvalidatedException` deletes and recreates it and retries once.
Without that, enrolling a new fingerprint would brick the app behind its own
gate. The credential KEK (`telemux.biometric.kek.v1`) keeps its **non-healing**
*native* decrypt path: `initEncryptCipher` recreates a lost key silently, but
`initDecryptCipher` never does — it reports upstairs, with two codes:
`key_invalidated` (the system revoked the key after a biometric enrollment
change) and `key_missing` (the Keystore entry is gone entirely). The
regeneration decision belongs to the Dart layer, because only Dart knows about
the wrapped-DEK blob: on either code it deliberately discards the blob together
with the KEK and re-keys, accepting that secrets sealed under the old DEK must
be re-entered. `unavailable` stays transient and destroys nothing. The gate
never touches the KEK alias.

**Prompt states are mapped honestly**, not collapsed into a generic failure:
`ERROR_LOCKOUT` → `lockout`; `ERROR_LOCKOUT_PERMANENT` → `lockout_permanent`;
`ERROR_TIMEOUT` → `timeout`; `ERROR_NO_BIOMETRICS` / `ERROR_HW_NOT_PRESENT` /
`ERROR_HW_UNAVAILABLE` → `unavailable`; user cancel / negative button /
`ERROR_CANCELED` → `auth_canceled`. Every channel reply is a fixed literal
string: `errString`, exception text, and key material never cross the channel.

**One prompt at a time.** `BiometricPromptCoordinator` serialises every prompt
(gate, wrap, and unwrap) through a single slot; a busy request is refused with
`auth_in_progress` rather than queued. The slot is reclaimed by **owner
liveness** — an Activity that was destroyed mid-prompt releases it — never by a
timer, so a slow-but-live prompt keeps its slot and two prompts can never be
shown at once.

**Accepted consequence:** a device whose only enrolled biometric is Class 2 can
no longer unlock TeleMux. There is no fallback; this is a deliberate product
decision, taken because a Class 2 biometric was never an acceptable root for
SSH credential access.

## Foreground terminal service, root access, and screen exposure

`TerminalForegroundService` accepts no profile, host, user, pane, command, or
terminal fields from Dart. Its notification channel is
`telemux.active_terminal.v1`; the only visible title/text are `TeleMux` and
`Terminal session active`. The notification tap reopens the launcher Activity,
which is still covered by the Flutter privacy gate.

On Android 13 and newer, denied notification permission prevents the service
from starting. The Dart supervisor treats that as foreground-only Live behavior,
not as permission to continue hidden SSH traffic. The service is non-sticky,
has no boot receiver, removes its notification and stops itself on task removal,
and emits only a payload-free best-effort `taskRemoved` event. It is not a
reconnect service and does not persist or open a connection by itself.

Class 3 biometric root access is required at every cold start and after the app
returns from a true hidden or paused state. There is no runtime setting to
bypass it and no separate pane-level prompt. Cancelled, unavailable,
timed-out, locked-out, or failed authentication keeps the root overlay opaque;
terminal reopen, recovery, and remote resize activity wait for a successful
unlock. Re-prompting after backgrounding comes from the `AppLockController`
lifecycle restart, not from any plugin-level persistence setting.

Screenshots and Recents previews are deliberately allowed by the product
decision. They can expose terminal output, connection metadata, or other screen
content after unlock. Users must avoid taking screenshots or leaving Recents
previews visible in sensitive contexts; this behavior is not a screen-privacy
control.

## Secure Storage

`FlutterSecureStorageClient` wraps `flutter_secure_storage` behind a tiny `SecureStorageClient` interface. The production adapters are:

- `FlutterSecureSensitiveValueStore` for SSH passwords, private keys, and passphrases;
- `FlutterSecureHostKeyTrustStorage` for the encoded host-key trust document.

The adapter exposes only read, write, and delete. It does not expose key enumeration, delete-all, listener APIs, or non-secret settings storage.

TeleMux Android options use RSA OAEP key wrapping, AES-GCM data encryption, migration on algorithm changes, biometric enforcement disabled, and reset-on-error disabled. Reset-on-error is disabled so storage failures surface to the sanitized repository/provider layers instead of silently deleting secrets.

## Pending Verification

- Real-device secure-storage read/write/delete behavior is not yet verified.
- Release builds require a non-empty ignored `android/key.properties` and an
  existing configured keystore; final signing provenance and artifact inspection
  remain pending for each release.
- Runtime packet capture has not been performed.
- Real-device verification of credential enrollment and first-use host-key approval has not been performed.
- On a biometric-enrolled modern Android device, verify the mandatory
  cold-start and background-return prompt, screenshot behavior after unlock,
  and the accepted Recents exposure risk. These observations are pending.

**Owed: the Class 3 gate's security claims are not covered by any test.** The
Kotlin and Dart suites are green and the APK builds, but neither speaks to OS
behavior — the Dart tests mock the channel, and `BiometricGate` is entirely
framework-bound. None of the following has been observed on a device or
emulator, and the green suite must never be presented as covering them:

- the OS prompt **refuses a weak-only (Class 2) enrolment** — the guarantee the
  `doFinal` exists to enforce, and the whole point of the change;
- the **gate key self-heals after enrolling a new fingerprint** — i.e. unlock
  still works instead of the app bricking itself behind its own gate;
- **lockout and permanent lockout surface distinctly** through the real prompt.

All three need a real device or emulator with an enrolled fingerprint, on a
**modern API level** — the only kind now in the supported range. Raising `minSdk`
to 30 removed the old-level arm of this requirement, but it closed none of the
three observations themselves: each is still unmade.

## Update — 2026-07-03

Storage keys are part of the Android secure-storage boundary. The `flutter_secure_storage` Android implementation can include storage key names in platform log messages on storage error or migration paths, so TeleMux secure-storage keys must be opaque and non-sensitive. Do not encode hostnames, usernames, display names, paths, tmux session names, or raw connection labels into keys, even when the values are encrypted and app-level exceptions are sanitized.

## Update — 2026-07-04

The 2026-07-04 current-head release-evidence pass ran `flutter analyze`, the
full Flutter test suite, and both APK builds after the workspace input
auto-capture source changes. Analyze passed, and the full test suite passed with
261 tests after sandbox bind escalation.

Both APK variants built successfully:

- debug APK: `build/app/outputs/flutter-apk/app-debug.apk`, 184398505 bytes, SHA-256 `0d33c90af8b83efe2410a7203676b1a369e8a6ffb045370b536f09cbec91eeb4`;
- release APK: `build/app/outputs/flutter-apk/app-release.apk`, 55653854 bytes, SHA-256 `2cfb8bcf7d6447046b1bd5a2f04860829eb1ecb32bf9a441b0ceebc9171dac44`.

`aapt dump permissions` on both APKs reported only `android.permission.INTERNET` and `com.badggit.telemux.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`. The dynamic receiver permission is app-scoped; it is not an external network permission. `INTERNET` remains broad and still requires TeleMux's app-level SSH target resolver and lifecycle gates before any socket is opened.

Targeted forbidden-token scans over the debug and release APKs found no exact markers for hosted fonts, telemetry, analytics, crash reporting, Firebase, Sentry, `url_launcher`, third-party app branding, or known external asset domains. This is static release evidence only. Real-device secure-storage verification, release signing evidence, runtime packet capture, and real SSH/tmux integration evidence remain pending, and no SOC2 compliance claim follows from these checks alone.

## Update — 2026-07-12: baseline changed; final artifact verification required

The 2026-07-04 APK evidence predates the local-auth and foreground-service
permission surface. It remains historical evidence for that older artifact and
must not be reused as a permission or signing verdict for the next release. The
final verification must rebuild the APK, dump its merged permissions, inspect
the service declaration, and confirm on an Android device that notification
payloads remain generic. See
[`terminal-continuity-auth-verification.md`](../security/terminal-continuity-auth-verification.md)
for the required acceptance checklist and the current pending status.

## Update — 2026-07-16: three asserted controls corrected

A verification pass against the code and the platform sources found this document
asserting three controls that did not hold as written. All three were corrected
above, and no code changed *in that pass*. A later pass the same day changed the
code — `minSdk` was raised to 30 and the backup rules were rewritten — which
superseded or closed items 1-3. They are kept below as the record of what the
document once claimed and why it was wrong; the sections above, not this list,
state today's posture.

1. **The API 28-29 Class-3 mechanism was misstated.** This document claimed the
   gate key is created with `AUTH_BIOMETRIC_STRONG` authentication parameters on
   levels where that was impossible: `setUserAuthenticationParameters` and
   `AUTH_BIOMETRIC_STRONG` were both added in API 30 (confirmed against the API 30
   diff and against `KeyGenParameterSpec.java` on the `android10-release` branch,
   where neither symbol exists), and the gate applied them only on `SDK_INT >= R`.
   *Superseded on 2026-07-16 by the `minSdk = 30` raise:* the branch was deleted,
   the binding is now unconditional, and the claim the correction refuted has
   become true for the whole supported range. The `doFinal` remained load-bearing
   throughout and is unchanged.
2. **A Class 3 gap on the pre-Android-10 levels was surfaced, not closed.** The
   Keystore-release rule is citable from the Android 10 (API 29) CDD onward only;
   the Android 9 CDD has no Strong / Weak / Convenience taxonomy, so the levels
   below it had no citable Class 3 basis. *Closed on 2026-07-16 by the release
   condition this document itself named:* those levels were dropped from the
   supported range by raising `minSdk` to 30. The corresponding "Owed" block is
   gone with them.
3. **`data_extraction_rules.xml` was claimed to exclude all app data.** At the
   time of the correction it did not — one `domain="root"` rule left eight
   traversals open. *Fixed on 2026-07-16:* all nine domains are now enumerated
   under each of `<cloud-backup>` and `<device-transfer>`, and the original claim
   holds. See "Backup and Device Transfer".
4. **The manifest posture list omitted the `<queries>` `PROCESS_TEXT` block.** An
   exhaustive-looking list with a hole reads as a guarantee; the block is now named
   and characterised.

## Related

- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [SSH Target Resolution](./security-local-target-policy.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [SSH Credential Boundaries](./security-ssh-credential-boundaries.md)
- [Host Key Trust Persistence](./security-host-key-trust-persistence.md)
