# TeleMux — Project Wiki

A curated knowledge base for this repository. Each article documents a durable
piece of the system — architecture, workflows, integrations, conventions —
discovered while working on the codebase. Transient task notes, in-flight bugs,
and PR-specific context do **not** belong here.

> Wiki content is treated as public. Never commit secrets, credentials,
> customer data, or internal hostnames into these files.

Last updated: 2026-07-14

## How to use this wiki

- Browse the **Documentation files** section below to find a topic.
- Each article is self-contained; read articles, not the whole wiki.
- File names use a category prefix (`architecture-`, `feature-`, `api-`, etc.)
  so related articles cluster together alphabetically.

## Documentation files

### Architecture

- [**Project Scope**](./architecture-project-scope.md) — Defines TeleMux as an Android tmux client with an explicit SSH-only destination policy.

### Features

- [**Connection Flow**](./feature-connection-flow.md) — Documents the active connection Riverpod state, credential resolver boundary, password-enrolled profile handoff, host-key approval UI boundary, and lifecycle handoff.
- [**Connection Profiles**](./feature-connection-profiles.md) — Documents the SSH target profile model, validation, secure-storage codec/repository boundary, Riverpod state, password/private-key enrollment, and add/list/delete UI.
- [**Streaming Terminal**](./feature-streaming-terminal.md) — Documents the shared SSH-PTY streaming pipeline for plain shells and live tmux panes, including the guarded xterm engine, byte encoder, device-only resize, bounded route cleanup, and serialized command-wrapper lifecycle.
- [**Terminal ANSI Rendering**](./feature-terminal-ansi-rendering.md) — Documents the ANSI SGR parser and captured pane content `TextSpan` bridge for local styled rendering.
- [**Tmux Live Attach**](./feature-tmux-live-attach.md) — Documents stable pane attachment, the persisted Live focus choice, geometry-preserving attach, guarded shared-zoom restoration, and lifecycle guards.
- [**Tmux Workspace UI**](./feature-tmux-workspace-ui.md) — Documents the preview-only workspace, settings-gated Capture/Live pane routing and focus choice, input modes, capture budgets, display-safe labels, and lifecycle guards.

### Integrations

- [**Xterm.dart Integration**](./integration-xterm.md) — Documents the pinned `xterm` 4.0.0 emulator: key 4.0.0 API, the `GuardedStreamingTerminal` hardening against hostile remote output and its accepted limitations, its no-egress/OSC-52-inert security posture, and the verified UTF-8/app-key/Riverpod gotchas.

### Configuration

- [**Flutter Foundation Configuration**](./config-flutter-foundation.md) — Records the initial Flutter package, analyzer, dependency, and durable documentation ignore-policy baseline.

### Conventions

- [**Dart & Flutter Coding Rules**](./conventions-dart-coding-rules.md) — A distilled rulebook of the project's Dart/Flutter conventions (explicit types, immutable models, sealed unions, typed exceptions, generation-guarded async, no-codegen Riverpod, widget lifecycle, secrets handling, tests) with short examples and the traps that bite hardest.

### Workflow

- [**Agent Orchestration**](./workflow-agent-orchestration.md) — Describes how the main orchestrator should delegate bounded work, manage reports, and request wiki updates from agents.
- [**External Code Review**](./workflow-external-code-review.md) — Describes how permissively licensed third-party dependencies must be reviewed before adoption.

### Security

- [**Android Platform Baseline**](./security-android-platform-baseline.md) — Documents the Android-only scaffold, minimal manifest posture, the native Class 3 (STRONG) biometric gate and its owed device verification, backup/data-extraction controls, and secure-storage adapters.
- [**Dartssh2 Client Boundaries**](./security-dartssh2-client-boundaries.md) — Documents the `dartssh2` socket, host-key, authentication, and logging boundaries that TeleMux connection code must wrap.
- [**Host Key Trust Persistence**](./security-host-key-trust-persistence.md) — Documents the fingerprint-per-(canonical host, port) trust rule, keyType-as-metadata, the shared canonicalisation, restore-not-re-approve loading, `forgetHost`, and the codec/repository boundary that persists pins without leaking failure details.
- [**SSH Destination Policy**](./security-local-only-runtime-policy.md) — Captures the explicit DNS-and-SSH runtime policy and verification evidence expectations.
- [**SSH Target Resolution**](./security-local-target-policy.md) — Documents SSH target validation, DNS resolution, candidate fallback, and test coverage.
- [**Sensitive Data Redaction**](./security-sensitive-data-redaction.md) — Documents the shared helper for masking short secrets and truncating longer sensitive values.
- [**SSH Connection Lifecycle**](./security-ssh-connection-lifecycle.md) — Documents the lifecycle layer that resolves explicit SSH targets, enforces host-key trust, authenticates, and exposes `SshExecClient`.
- [**SSH Credential Boundaries**](./security-ssh-credential-boundaries.md) — Documents password and private-key enrollment, opaque credential references, secure-storage cleanup, and provider-ordering boundaries.
- [**Tmux Paste SSH Executor**](./security-tmux-paste-ssh-executor.md) — Documents the SSH exec port, minimal `dartssh2` adapter, and tmux paste executor that keep paste payloads out of commands, logs, and exceptions.
- [**Tmux Stdin Paste Requests**](./security-tmux-stdin-paste-requests.md) — Documents the stdin-oriented tmux paste request API that keeps pasted payloads out of command strings.
- [**Tmux Workspace Discovery**](./security-tmux-workspace-discovery.md) — Documents the SSH output execution path and typed tmux workspace discovery/capture service.
