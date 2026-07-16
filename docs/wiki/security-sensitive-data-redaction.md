# Sensitive Data Redaction

## Overview

`redactSecret` is the shared helper for displaying sensitive values without exposing them in full. It exists because TeleMux must not reveal private keys, passwords, passphrases, pasted text, terminal contents, or other secret-like values in UI text, logs, reports, or diagnostics.

## Where it lives

- `lib/services/security/redaction.dart:1` defines `redactSecret`.
- `test/services/security/redaction_test.dart:5` covers the helper behavior.
- `docs/architecture/baseline.md:106` records the current baseline description.

## How it works

The helper has three deterministic cases:

- empty input stays empty;
- non-empty values with six or fewer characters are fully masked with `*`, unless that would return the original value, in which case `[redacted]` is returned;
- longer values keep only the first three and last three characters with a middle redaction marker.

If a longer value would already equal its redacted form, the helper inserts `[redacted]` in the middle so the output is not identical to the input.

## How to use it

Use `redactSecret` before showing or persisting any sensitive value outside secure storage:

```dart
final displayValue = redactSecret(secretValue);
```

Expected examples:

- `redactSecret('')` returns `''`;
- `redactSecret('abc')` returns `'***'`;
- `redactSecret('abcdef')` returns `'******'`;
- `redactSecret('abcdefg')` returns `'abc...efg'`;
- `redactSecret('abc...xyz')` returns `'abc...[redacted]...xyz'`.

## Constraints and gotchas

- Redaction is not encryption and must not be used as storage protection.
- Do not pass secrets into logs, reports, command strings, exception messages, or test snapshots before redaction.
- Very short secrets are masked instead of truncated because first-three/last-three display would reveal the entire value.
- The helper is display-oriented; secure storage and in-memory secret lifecycle still require separate controls.

## Related

- [SSH Destination Policy](./security-local-only-runtime-policy.md)
