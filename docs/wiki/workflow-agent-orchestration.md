# Agent Orchestration

## Overview

TeleMux development can use a main orchestrator plus supporting sub-agents for implementation, review, and documentation work. The goal is to keep the main context focused while letting bounded workers handle concrete, reviewable slices.

## Where it lives

- `docs/reports/2026-07-02-03-27-main-guide.md` records the local orchestration guide for the current workspace.
- `docs/reports/` stores timestamp-prefixed working briefs for agents.
- `docs/wiki/` stores durable project knowledge that should survive beyond one task.

## How it works

The main orchestrator should:

1. Keep the overall product and security context.
2. Split work into small, non-overlapping slices.
3. Give agents self-contained briefs with exact file ownership.
4. Let agents finish unless there is a clear reason to interrupt.
5. Review returned changes before assigning the next slice.
6. Ask agents to run `$wiki-update` after completed waves when they discover durable project knowledge.

Working briefs belong in `docs/reports/` and must use a `YYYY-MM-DD-HH-MM` filename prefix. Durable findings belong in `docs/wiki/` and should be written in English.

## How to use it

Use one brief per bounded wave. A good agent brief includes:

- the exact files or directories the agent owns;
- files and directories the agent must not touch;
- security constraints specific to the slice;
- required verification commands;
- whether the agent is allowed to edit files or should only report findings.

Example brief file name:

```text
docs/reports/2026-07-02-03-45-agent2-micro1.md
```

After a coding or review wave produces durable knowledge, send the agent a short follow-up:

```text
Run $wiki-update for durable findings from your completed wave. Do not document transient task status.
```

## Constraints and gotchas

- Do not interrupt slow agents just because they have not produced a patch immediately.
- Do not poll tmux agent panes too often; use longer intervals so the main context is not spent on status checks.
- Do not let multiple agents write the same files at the same time.
- Do not commit from an agent unless the user explicitly asks for a commit.
- Wiki updates must not contain secrets, hostnames, credentials, private keys, customer data, or transient task notes.
- Reports under `docs/reports/` are working notes and are ignored by git in the current baseline.

## Related

- [External Code Review](./workflow-external-code-review.md)
- [Project Scope](./architecture-project-scope.md)
