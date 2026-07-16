# Project Scope

## Overview

TeleMux is an Android client for browsing and controlling tmux sessions, windows, and panes over SSH. The user explicitly selects each saved IP address or DNS hostname; the server side is expected to need only a standard SSH daemon and tmux.

## Where it lives

- `AGENTS.md` defines TeleMux's explicit SSH-only destination policy.
- `AGENTS.md:14` states that no TeleMux agent, daemon, cloud relay, pairing server, or external service is allowed.
- `AGENTS.md:31` through `AGENTS.md:36` list the core product capabilities.

## How it works

The intended system boundary is:

```text
Android device
  -> explicit user-configured SSH connection
  -> selected SSH host running sshd
  -> tmux sessions, windows, and panes
```

Core capabilities are limited to:

- direct SSH connection to an explicitly selected trusted host;
- tmux session, window, and pane navigation;
- terminal rendering with ANSI color support;
- mobile-friendly terminal key input;
- SSH key management through platform-backed secure storage;
- foldable and variable screen-size support when it does not expand the security surface.

## Constraints and gotchas

Several features are not part of the baseline unless a separate security review approves them:

- notification rules;
- deep links;
- SFTP and image transfer;
- background connection maintenance;
- biometric unlock;
- external source-code links;
- runtime font selection;
- iOS, desktop, web, or non-Android platform support.

## Related

- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [External Code Review](./workflow-external-code-review.md)
