# Terminal Continuity and Authentication Verification

Last updated: 2026-07-13

## Scope and evidence status

This checklist covers Capture viewport fitting, pane-targeted Live continuity,
tmux history scrolling, mandatory biometric root access, and the user-approved
screen-exposure trade-off. It separates source/test evidence from AVD and
real-device observations. It does not claim SOC2 compliance, device
compatibility, runtime SSH-only enforcement, or release readiness by itself.

The static checks described below can verify source and test contracts. Manual
real-device observations remain pending until performed on an actual enrolled
device; this document does not infer them from unit tests.

## Implemented static behavior

- `AppPrivacyGate` sits above the application entry. Until it unlocks, the
  protected tree cannot receive pointer, focus, keyboard, or accessibility
  interaction.
- Root access is mandatory at cold start and after a true `hidden` or `paused`
  return. There is no runtime opt-out and no separate pane-level biometric flow.
  Repeated lifecycle notifications and Retry requests are coalesced.
- The gate is a **native** `BiometricPrompt` (`BiometricGate.kt`) over a typed
  platform channel; there is no Dart authentication plugin. Only a **Class 3
  (STRONG)** biometric is accepted — `setAllowedAuthenticators(BIOMETRIC_STRONG)`
  plus a `CryptoObject`-bound `doFinal` on a key requiring
  `AUTH_BIOMETRIC_STRONG`. The prompt is biometric-only; Android system device
  credentials cannot unlock TeleMux, and biometric material never enters Dart.
  **Accepted consequence:** a Class 2-only device can no longer unlock the app.
- Enrollment refresh, cancellation, timeout, temporary/permanent lockout,
  unavailable hardware or enrollment, and platform errors fail closed with
  generic Retry/Exit UI. They do not reveal the protected application.
- A prompt that the platform persists across a real background transition can
  complete once after return without a duplicate root prompt. A prompt not yet
  started is retried only after foreground return and fresh enrollment checking.
- While root access is locked or a prompt is pending, plain-shell reopening,
  foreground-only Live opening/recovery, and remote terminal resize remain
  deferred. A successful root unlock releases the relevant deferred work once;
  failure leaves it closed. A healthy background-capable Live session remains
  subject to its foreground-service rules but is not exposed through the UI
  before root unlock.
- The terminal resume descriptor is read only after unlock and still requires a
  generic confirmation before profile lookup, SSH activity, or Live navigation.
  It carries opaque routing fields only, never labels, host/user/address data,
  terminal bytes, scrollback, commands, or viewport geometry.
- Capture viewport leases and Live recovery remain generation-guarded, use
  sanitized errors, and preserve the SSH target, host-key, and credential
  boundaries. The explicit DNS-and-SSH-only destination policy and no-telemetry
  baseline are unchanged. Static scans are not evidence of runtime network
  behavior.
- `C-RET` reaches the streaming PTY as CSI-u `ESC[13;5u`. A Live attach uses a
  temporary owner-guarded, server-wide tmux extended-key lease so that this
  modified Return reaches the selected tmux client. The lease snapshots the
  first option value, hands ownership to a newer Live wrapper, and restores only
  when the current owner exits. It does not use a separate SSH exec path.
- Workspace waits for the saved terminal-engine setting and opens Capture or
  Live accordingly. Terminal Settings is the sole engine selector; Capture has
  no direct bolt control that changes engine. A Settings Capture-to-Live route
  retains its opaque profile reference and canonical pane target.
- Screenshots and Recents previews are deliberately enabled by user decision.
  They can expose unlocked terminal output, connection metadata, or other screen
  data. Users must avoid screenshots and visible Recents previews in sensitive
  contexts; this is an accepted product risk, not a privacy guarantee.

## Mandatory automated verification

Run the following after all source, dependency, version, and signing changes.
Record exit status, Flutter/Dart versions, commit SHA, APK version code, artifact
size, and SHA-256 in the release record.

```bash
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub
aapt dump permissions build/app/outputs/flutter-apk/app-debug.apk
! rg -n "FLAG_SECURE" android/app/src/main
```

Required outcomes:

- analyzer reports no issues and the full Flutter suite passes, including the
  Live extended-key lease, Capture routing, local-auth, root-gate, lifecycle,
  and Android screenshot-policy regressions;
- the debug APK builds from final source and its permissions match the documented
  connectivity, biometric, and foreground-service surface plus the app-scoped
  dynamic receiver permission;
- source has no Android screenshot-block invocation, while the static policy
  test confirms that screenshots are not prevented by the app;
- final release signing and artifact inspection are repeated after the version
  increment. Earlier artifact evidence is not a substitute.

## AVD and real-device acceptance matrix

| Area | Required scenario | Status |
| --- | --- | --- |
| Capture | Split pane fits the measured grid; rotation and keyboard cause bounded resize; Back/background restore shared state; paused/follow captured scroll remains usable. | Pending AVD and real tmux target |
| Plain SSH scroll | Normal-buffer touch scroll remains local; an alternate-screen program is not forced into tmux copy-mode. | Pending AVD |
| Live pane scroll | Long upward/downward gestures traverse the selected pane's tmux history; the live tail exits TeleMux-owned copy-mode; pre-existing copy-mode survives. | Pending AVD and real tmux target |
| Live continuity | With notification permission, Home/app switch/screen lock keeps the eligible PTY/xterm state; denied permission uses foreground-only cleanup. | Pending AVD and real device |
| Task removal | Recents removal stops the service and performs guarded terminal cleanup; service is absent after Back, disconnect, and removal. | Pending AVD |
| Mandatory biometric root access | On an enrolled modern Android device, cold launch and a true Home/background return stay opaque until biometric success. Cancel, lockout, unavailable enrollment, and refresh failure remain opaque; no device credential unlock is accepted. | Pending real device |
| Class 3 prompt enforcement | The OS prompt **refuses a weak-only (Class 2) enrolment**. This is the guarantee the `CryptoObject` `doFinal` exists to enforce and the reason `local_auth` was removed; no unit test can cover it. Required on **both API 28-29 and a modern level** — 28-29 is where `canAuthenticate(BIOMETRIC_STRONG)` is advisory and the Keystore operation is the only real enforcement. | Pending real device/emulator |
| Gate key self-heal | After enrolling a **new fingerprint**, unlock still succeeds: `telemux.biometric.gate.v1` is invalidated, deleted, recreated, and retried once, instead of the app bricking itself behind its own gate. Confirm the credential KEK's separate non-healing native decrypt path still surfaces `key_invalidated`, and `key_missing` when the Keystore entry is absent; the Dart layer then discards the wrapped blob and re-keys on either code. That Dart self-heal is covered by unit tests only, and the native `MissingKeyException` arm has no automated coverage at all — this row is the only check of both on a real key. | Pending real device/emulator |
| Distinct lockout states | Temporary lockout and permanent lockout surface **distinctly** through the real prompt (`lockout` vs `lockout_permanent`), not collapsed into a generic failure. | Pending real device/emulator |
| Host-key algorithm aliasing | The same RSA host key re-offered under a renegotiated signature algorithm (`ssh-rsa` / `rsa-sha2-256` / `rsa-sha2-512`, identical fingerprint) reconnects **without** a prompt; a different key under a previously unseen key type is **rejected**, not shown as first-use approval. `Forget host key` restores first-use approval for a legitimately re-keyed target. | Pending controlled SSH target |
| Screenshot and Recents risk | After root unlock, taking a screenshot succeeds and Recents can display screen data. Verify only with non-sensitive test content and confirm the user-visible exposure warning is understood. | Pending real device |
| Live Ctrl+Enter | In Codex and Claude Code, Live `C-RET` creates the distinct Ctrl+Enter line behavior while ordinary input remains unaffected. | Pending real tmux target and enrolled Android device |
| Recovery | PTY-only failure, transport loss, SSH restart, retry/Back race, missing pane, and host-key mismatch remain generic and do not connect to a wrong target. | Pending controlled SSH/tmux target |
| Process recreation | Gate appears first; the resume offer appears only after root unlock; no network precedes confirmation; decline clears the descriptor. | Pending AVD and real device |

For an active granted Live session, inspect:

```bash
adb -s <emulator> shell dumpsys activity services com.badggit.telemux
adb -s <emulator> shell dumpsys notification --noredact
```

The service must exist only while its Live route is active. The notification
must contain only the fixed generic text and no terminal output, profile values,
host values, pane values, commands, or test markers.

## SSH destination and artifact checks

After the final debug/release build, investigate every scan match instead of
suppressing it:

```bash
rg -n "firebase|sentry|analytics|telemetry|crashlytics|google_fonts|url_launcher|http://|https://|BOOT_COMPLETED|RECEIVE_BOOT_COMPLETED" lib android pubspec.yaml pubspec.lock
strings build/app/outputs/flutter-apk/app-debug.apk | rg -i "firebase|sentry|crashlytics|segment|amplitude|fonts\\.gstatic|googleapis|SENSITIVE_PROFILE_MARKER|SENSITIVE_HOST_MARKER|SENSITIVE_PANE_MARKER"
```

Package-resolution URLs in `pubspec.lock`, framework symbols, or documented
false positives must be labelled as such. A scan alone is not proof of runtime
behavior. Capture traffic on a controlled network while exercising an explicit
IP or DNS SSH target, biometric root access, background continuity, and
recovery. The required retained evidence is DNS only when needed for the
explicit hostname plus SSH only to the selected target. This remains pending
until the capture is reviewed.

## Final release checklist

- [ ] Re-run analyzer and the full test suite from the final commit.
- [ ] Build the signed release APK after the final version increment.
- [ ] Verify the APK package/version code with `aapt` and record SHA-256, size,
  signing provenance, and release path.
- [ ] Re-dump permissions and inspect service/notification behavior on the AVD.
- [ ] Complete the real-device mandatory-biometric, screenshot,
  Recents, and Live Ctrl+Enter rows with non-sensitive test data.
- [ ] Complete controlled-network capture and retain the reviewed result.
- [ ] Confirm no secret, terminal payload, or connection metadata appears in
  logs, notifications, documentation, or artifact-scan output. Treat screenshots
  and Recents as intentionally user-visible exposure rather than a protected
  channel.
