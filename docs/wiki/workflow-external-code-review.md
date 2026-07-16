# External Code Review

## Overview

TeleMux may reuse permissively licensed third-party code and dependencies, but every added piece must be reviewed before adoption. The review goal is to preserve the explicit SSH-only destination policy and avoid hidden runtime egress.

## Where it lives

- `AGENTS.md:16` through `AGENTS.md:24` require review of every imported dependency, source file, feature, permission, and runtime behavior.
- `AGENTS.md:205` through `AGENTS.md:217` (`## External Code Review Rules`) define the external code review rules.
- `AGENTS.md:237` through `AGENTS.md:242` (`## Dependency Rules`) define dependency review rules.

## How it works

Prefer importing small reviewed dependencies instead of pulling in large subsystems. Each imported dependency should be checked for:

- external network access;
- telemetry;
- analytics;
- crash-reporting SDKs;
- runtime asset loading;
- secret handling;
- terminal input/output logging;
- Android permissions;
- dependency side effects;
- SSH host key verification behavior;
- randomness quality for key generation.

## How to use it

For each candidate file or dependency:

1. Identify why it is needed.
2. Search for URLs, hostnames, socket calls, telemetry SDKs, and hosted asset loaders.
3. Review Android permissions or platform integration changes.
4. Check storage behavior for secrets and sensitive metadata.
5. Check logging paths for terminal content, paste buffers, credentials, and SSH command output.
6. Record review notes before adoption.

## Constraints and gotchas

- Runtime font loaders must be replaced with locally bundled fonts or disabled completely.
- URL launcher behavior should be avoided in production builds.
- Notification libraries need a separate notification threat model before use.
- Connectivity libraries must not be treated as evidence that traffic follows the explicit SSH-only destination policy.
- Cryptographic key generation must use cryptographically secure randomness.
- Android backup must be disabled or tightly scoped before sensitive state exists.

## Related

- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [Project Scope](./architecture-project-scope.md)
