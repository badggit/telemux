# Flutter Foundation Configuration

## Overview

TeleMux now has a minimal Flutter/Dart project foundation that keeps the package private, pins the first reviewed dependencies, and turns on strict analyzer language checks. The configuration is intentionally narrow so early Android, SSH, storage, and state-management work starts from an auditable baseline.

## Where it lives

- `pubspec.yaml:1` sets the package name to `telemux`.
- `pubspec.yaml:3` keeps the package unpublished with `publish_to: 'none'`.
- `pubspec.yaml:7` through `pubspec.yaml:9` define the Dart and Flutter SDK floors.
- `pubspec.yaml:11` through `pubspec.yaml:19` pin the runtime dependencies, and `pubspec.yaml:21` through `pubspec.yaml:26` pin the test/lint dependencies.
- `analysis_options.yaml:1` includes `package:flutter_lints/flutter.yaml`.
- `analysis_options.yaml:3` through `analysis_options.yaml:10` configure analyzer exclusions and strict language checks.
- `.gitignore:1` through `.gitignore:12` keep generated reports ignored while allowing durable documentation directories.

## How it works

The initial dependency set is explicit:

```yaml
dependencies:
  cryptography: ^2.9.0
  dartssh2: 2.18.0
  flutter:
    sdk: flutter
  flutter_riverpod: 3.1.0
  flutter_secure_storage: 10.0.0
  shared_preferences: 2.5.4
  xterm: 4.0.0
```

`flutter_lints` is pinned as a dev dependency and `analysis_options.yaml` enables:

- `strict-casts`;
- `strict-inference`;
- `strict-raw-types`.

Generated Dart files are excluded from analyzer processing through `analysis_options.yaml` patterns for `**/*.g.dart` and `**/*.freezed.dart`.

The documentation ignore rules distinguish transient reports from durable docs:

- `docs/reports/**` and `docs/public-reports/**` stay ignored;
- `docs/wiki/**`, `docs/architecture/**`, and `docs/security/**` are explicitly allowed.

## How to use it

Use the baseline commands from `AGENTS.md` once Flutter is installed in the local environment:

```bash
flutter analyze
flutter test
```

When adding a dependency, update `pubspec.yaml` with a pinned version and review the package against TeleMux's explicit SSH-only destination and no-telemetry requirements before adopting it.

## Constraints and gotchas

- Do not add forbidden runtime packages such as hosted font loaders, URL launchers, biometric unlock packages, connectivity-status packages, telemetry SDKs, analytics SDKs, crash reporters, or foreground/background task packages without a separate security review.
- `shared_preferences` is suitable only for non-secret settings. Secrets belong in platform-backed secure storage.
- Ignored reports under `docs/reports/**` and `docs/public-reports/**` should not be force-added unless the exact ignored path is explicitly approved.

## Related

- [Project Scope](./architecture-project-scope.md)
- [SSH Destination Policy](./security-local-only-runtime-policy.md)
