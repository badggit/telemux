# TeleMux

A security-focused Android client for driving **tmux over SSH** from your phone.
Browse and control tmux sessions, windows, and panes on a remote host — with no
agent, daemon, cloud relay, or companion service on the server. All it needs is a
standard SSH daemon and tmux.

- Website: https://telemux.vercel.app
- Video tour (1:54): https://telemux.vercel.app/#tour

## Focus: tmux over SSH

- Connect to an explicitly saved SSH target (IP address or DNS hostname).
- Browse the live tmux tree — sessions → windows → panes — with a workspace tree
  and pane previews.
- Open any pane in an interactive terminal with full ANSI color.
- The server side stays vanilla: `sshd` + `tmux`, nothing to install.

## Terminal (pane view) modes

Each pane opens in one of three modes, switchable in Terminal settings:

- **Live pane** (default) — a real interactive terminal, attached over SSH to the
  tmux session that owns the pane. Real-time output.
- **Focused Live** — Live, but temporarily focuses the selected pane in the shared
  tmux window (optionally fitting the window to your screen) and restores it when
  you leave.
- **Capture (adaptive)** — polls the pane and renders periodic snapshots. Lighter
  on battery and data, with tunable scrollback (capture lines) and refresh rate.

## Input methods

By default you type into the **live terminal** itself: in a Live pane the terminal
is directly interactive — tap it and your keystrokes stream straight to the remote
PTY over SSH. Two extra input aids are available per pane:

- **Live direct input** (⚡ toggle) — a dedicated field that streams keystrokes to
  the pane; a handy alternative typing surface.
- **Staged compose** — write and edit a command in a sheet, then send it at once.

Plus a mobile special-keys bar so you rarely need the soft keyboard:

- **MODE** — Shift+Tab, to cycle TUI modes (e.g. Claude Code).
- **C-b** tmux prefix, **ESC**, **TAB**, **⌫**, **\n** (insert a newline without
  submitting), and **RET** (submit).
- Sticky **CTRL** / **ALT** modifiers that apply to the next key press.
- Arrow keys and **four quick-command slots** (Q1–Q4) for one-tap custom commands.

## Security first

Security is the point of TeleMux, not an afterthought:

- **SSH-only destinations.** The only network traffic is DNS resolution for your
  chosen host and the SSH connection itself — no HTTP(S), cloud relay, update
  checks, remote config, telemetry, analytics, crash reporting, or hosted assets.
- **Mandatory host-key verification and pinning.** A first-use key needs explicit
  approval; a key that does not match any pin for that host and port fails the
  connection instead of continuing. Trust is pinned by fingerprint, so a host
  that legitimately re-keys is recovered with an explicit `Forget host key`
  action rather than a silent re-approval.
- **Biometric app-lock.** A **Class 3 (STRONG)** biometric is required to open or
  resume the app, and the credential-decryption key is dropped whenever the app
  locks. A device whose only enrolled biometric is Class 2 (weak) cannot unlock
  TeleMux — this is deliberate, and there is no fallback.
- **Encrypted credentials.** SSH keys, passwords, and passphrases live only in
  platform-backed secure storage (Android Keystore-backed).
- **No leakage.** Secrets, terminal contents, pasted text, and SSH output are
  never logged. Fonts are bundled locally.
- **Android-only, with minimal permissions.**

## Dependencies

Third-party packages are kept to a deliberate minimum, and every one is reviewed
for its runtime network behavior — none fetch remote assets, fonts, or telemetry.
The full runtime dependency set is:

- **`dartssh2`** — SSH client (connection, PTY, and command execution).
- **`xterm`** — terminal emulator and rendering.
- **`flutter_riverpod`** — state management.
- **`flutter_secure_storage`** — platform-backed secure storage (Android Keystore)
  for secrets.
- The app-lock gate has **no Dart dependency**: it is a native, strong-only
  (Class 3) `BiometricPrompt` built on `androidx.biometric` and reached through
  an app-owned platform channel.
- **`cryptography`** — cryptographic primitives for credential protection.
- **`shared_preferences`** — non-secret settings only.

Dev-only tooling (not shipped in the app): `flutter_lints`, `fake_async`,
`flutter_launcher_icons`.

## Personalization

- Themes: **Dark** (default), **Light**, and **Pink**.
- Keep the screen on while a terminal is open.
- Adjustable terminal font size.

## Build

Android only — a standard Flutter app:

```bash
flutter pub get
flutter run -d android        # debug
flutter build apk --release   # release
```
