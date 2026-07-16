# Dart & Flutter Coding Rules

## Overview

A distilled rulebook of how TeleMux code is actually written, derived by reading
the whole `lib/` tree (109 files, ~22.8k lines) and the `test/` suite. Follow it
so new code matches the existing style and so future agents stop making the same
avoidable mistakes.

The house style is **explicit, immutable, fail-closed, no-codegen, no-secrets-in-
strings**. The analyzer runs with `strict-casts`, `strict-inference`, and
`strict-raw-types` on top of `flutter_lints` (`analysis_options.yaml`), so
sloppy inference will not even compile clean.

Each rule below is: a short imperative statement, one line of *why*, and a
super-short real example with its reference file. Rules are grouped by topic;
the last section lists the traps that bite hardest.

---

## 1. Language & types

**1.1 — Write explicit types everywhere; do not use `var`.** The whole codebase
uses named types (only 2 `var` in all of `lib/`, both local byte counters); the
strict analyzer expects it.
```dart
final ThemeData theme = Theme.of(context);
for (final ConnectionProfile profile in profiles) { ... }
children: <Widget>[ ... ]
```

**1.2 — Never use `dynamic`.** Zero occurrences in `lib/`; read untyped JSON as
`Object?` and narrow with `is!` checks instead.
```dart
final Object? decoded = jsonDecode(encoded) as Object?; // host_key_trust_codec.dart
if (fieldValue is! int || fieldValue < 1 || fieldValue > 65535) throw ...;
```

**1.3 — Default every class to `final class`.** Inheritance is opt-in, not the
default; `final class` dominates (181 uses) — including private `State` and
value types. Do not `extends` a `final class`.
```dart
final class ConnectionProfile { const ConnectionProfile({...}); } // connection_profile.dart
final class _StreamingConsoleScreenState extends ConsumerState<...> { ... }
```

**1.4 — Model a closed set of outcomes with `sealed class` + `final class`
subtypes, and destructure with `switch`.** Exhaustive matching, no `default`
needed; the compiler catches an unhandled case.
```dart
sealed class TmuxWorkspaceDiscoveryResult { ... } // tmux_workspace_service.dart
case TmuxWorkspaceDiscoverySuccess(:final sessions): ...
```

**1.5 — Prefer records for throwaway tuples; do not invent a class for a pair.**
Ephemeral size/coordinate pairs are records.
```dart
({int cols, int rows})? _activeGrid; // capture_viewport_provider.dart
(int, int)? _latestViewportSize;      // streaming_terminal_provider.dart
```

**1.6 — Use `switch` expressions for value mapping, not `if`/`else` ladders.**
Terse and exhaustive.
```dart
String get label => switch (this) { // terminal_engine.dart
  TerminalEngine.liveStream => 'Live stream', ... };
```

---

## 2. Immutable models

**2.1 — Immutable model = `final class` + `const` constructor + all-`final`
fields.** No `@immutable`, no `Equatable`, no `freezed` anywhere (all zero) —
just the class modifier and manual members.
```dart
final class ConnectionProfile {
  const ConnectionProfile({required this.id, ...});
  final String id;
}
```

**2.2 — Hand-write `==` and `hashCode` with `Object.hash(...)`.** No codegen; the
project spells them out (16 `Object.hash` sites).
```dart
@override
int get hashCode => Object.hash(status, generation, failureKind, isForegroundOnly);
```

**2.3 — Hand-write `copyWith` as `field ?? this.field`; for *nullable* fields use
a sentinel or a `clearX` flag, never plain `null`.** `null` in `copyWith` is
ambiguous with "keep unchanged", so it cannot clear a field.
```dart
copyWith({..., bool clearForeground = false}) => // ansi_parser.dart
  ...(foreground: clearForeground ? null : foreground ?? this.foreground);
target: target == _unset ? this.target : target as T?, // tmux_workspace_provider.dart
```

**2.4 — Wrap stored/returned collections in `List<T>.unmodifiable(...)` in the
constructor.** Defends immutable state against outside mutation (17 sites).
```dart
: stdinBytes = List<int>.unmodifiable(stdinBytes) // tmux_commands.dart
sessions = List<TmuxSession>.unmodifiable(sessions);
```

**2.5 — Validate invariants in a (non-`const`) constructor body and throw a typed
exception; a value that violates its invariant must not exist.**
```dart
ActiveLiveTerminalGrid(...) { if (columns < 1 || columns > 500 || ...) throw ...; }
// active_live_terminal_intent.dart
```

**2.6 — Keep defaults as `static const` on the class and reuse existing constants
instead of literals.** Prevents a default drifting away from the value tests
assert against.
```dart
captureLines: TmuxCommands.paneConsoleLineLimit, // terminal_settings.dart defaults
```

---

## 3. Enums & serialization

**3.1 — Persist enums by an explicit string field, never by `.index`/`.name`.**
Enhanced enums carry a stable `storageValue`.
```dart
enum TerminalEngine { classicCapture('classic_capture'), liveStream('live_stream');
  const TerminalEngine(this.storageValue); final String storageValue; }
```

**3.2 — Parse stored enums with a static `fromStorageValue(String?)` that falls
back to a default and never throws.** An unknown/corrupt stored value must
degrade to a default, not crash.
```dart
static TerminalEngine fromStorageValue(String? v) {
  for (final e in values) { if (e.storageValue == v) return e; }
  return TerminalEngine.liveStream; }
```

**3.3 — Put UI labels in a separate `extension XLabel on Enum`, not in the enum
body.** The enum body holds only the storage contract; presentation is
separate.
```dart
extension TerminalEngineLabel on TerminalEngine { String get label => switch (this) {...}; }
```

**3.4 — Keep serialization out of models; codecs live in `services/**/*_codec.dart`
and are injected via a provider.** Models have no `toJson`/`fromJson`.
```dart
Provider<ConnectionProfileCodec>(... => const JsonConnectionProfileCodec());
```

**3.5 — Version storage keys (`...V1`) as `static const`.** Lets the schema
migrate without silently misreading old blobs.
```dart
static const String _keepScreenOnKey = 'terminal.keepScreenOn.v1';
```

---

## 4. Errors & exceptions

**4.1 — One error domain = an `enum XFailureKind` + a `final class XException
implements Exception` with a `required this.kind`.** Machine-readable causes
without string parsing (28 `implements Exception`).
```dart
enum SecretEnvelopeFailureKind { malformed, tampered }
final class SecretEnvelopeException implements Exception { final SecretEnvelopeFailureKind kind; }
```

**4.2 — An exception's `toString()` emits only `kind.name` (plus a numeric code
at most) — never host, user, command, pane id, payload, or any secret.** Error
strings leak into logs/UI; context is a leak.
```dart
String toString() => 'SecretEnvelope operation failed: ${kind.name}';
```

**4.3 — At a boundary, catch broadly with `on Object` and rethrow a *typed*
domain exception; never let a raw `dartssh2`/storage/platform error escape.**
Raw errors carry details and an unpredictable type.
```dart
try { pins = await _storage.readHostKeyPins(); }
on Object { throw const HostKeyTrustRepositoryException(kind: ...readFailed); }
```

**4.4 — Map platform/library codes to your own `kind` with a `switch`; do not
surface `PlatformException`/`LocalAuthException`.** Isolates native specifics.
```dart
static BiometricKeyFailureKind _kindForCode(String code) => switch (code) {
  'key_invalidated' => BiometricKeyFailureKind.invalidated,
  'key_missing' => BiometricKeyFailureKind.missing, _ => ...unknown };
```

**4.5 — Only `rethrow` a specifically-matched subset (after cleanup); convert
everything else.** Preserves timeout/limit/cancel semantics while blocking
generic leaks.
```dart
} on BiometricKeyException catch (e) {
  if (e.kind != BiometricKeyFailureKind.invalidated &&
      e.kind != BiometricKeyFailureKind.missing) rethrow;
  await _discardPersistedState(); ... }
```

**4.6 — Model *expected* outcomes as data (`sealed`/enum with `bool get
succeeded`); throw only for the *unexpected* or the *cancelled*.** Discovery/
capture return success|failure; input senders throw.
```dart
sealed class TmuxPaneCaptureResult { ... bool get succeeded; } // no throw on empty pane
```

**4.7 — Make cleanup/close helpers swallow errors (`on Object { return; }`).**
Closing must not throw and must still free the resource, nor mask the primary
error.
```dart
Future<void> _closeQuietly(c) async { try { await c.close(); } on Object { return; } }
```

---

## 5. Async, concurrency & resources

**5.1 — Guard every async state mutation with a monotonic generation counter +
a `_disposed` flag, and re-check *after every `await`* before writing state.**
This is the project's central concurrency invariant: a stale callback must
no-op, not overwrite a newer session.
```dart
final int generation = _nextGeneration();
... await something ...
if (!_canContinue(generation, rootAccessGeneration)) return; // recheck before state =
```

**5.2 — Serialize/dedupe an in-flight operation with the `late final Future` +
`identical` pattern; releasing the slot must check `identical`.** Forgetting
`identical` nulls out *someone else's* newer operation.
```dart
late final Future<void> tracked;
tracked = op().whenComplete(() { if (identical(_operation, tracked)) _operation = null; });
_operation = tracked; // active_terminal_supervisor_provider.dart _track
```

**5.3 — Put a `.timeout(...)` on every external async op; on timeout close the
resource and `rethrow`.** A lost native/socket reply otherwise hangs the caller
forever.
```dart
session = await sessionFuture.timeout(timeout);
} on TimeoutException { _closeLateSession(sessionFuture); rethrow; }
```

**5.4 — Cancel `StreamSubscription`s and close sessions in `finally`, on every
exit path.** Otherwise sockets/subscriptions leak on error or limit.
```dart
} finally { await stdoutSubscription.cancel(); await stderrSubscription.cancel(); }
```

**5.5 — Bound external byte streams with a hard limit and throw on overflow.**
Unbounded remote output is an OOM.
```dart
if (byteCount > maxBytes) throw const SshExecOutputLimitException();
```

**5.6 — Complete a `Completer` only under `if (!completer.isCompleted)`.** Racing
done/error events otherwise throw "already completed".
```dart
void _completeDone(Completer<void> done) { if (!done.isCompleted) done.complete(); }
```

**5.7 — Wrap fire-and-forget futures in `unawaited(...)`, and silence a late tail
with `.catchError((e, st) {})` where the channel may error after teardown.**
Marks intent and avoids the `discarded_futures` lint (97 `unawaited` sites).
```dart
unawaited(_streamEvents?.cancel());
unawaited(_cancelLateChannel(channel)); // whose body catchError-swallows a late error
```

**5.8 — Make dispose/release idempotent by caching the teardown `Future`.**
Double teardown and races are normal in UI.
```dart
Future<void> release() => _releaseFuture ??= _release(); // tmux_viewport_lease.dart
```

---

## 6. Riverpod (state management)

**6.1 — No codegen. Declare a top-level `final` provider with fully explicit
generics on both sides, backed by an imperative `Notifier`/`AsyncNotifier`.** No
`@riverpod`, no `.g.dart` anywhere — do not introduce it.
```dart
final AsyncNotifierProvider<TerminalSettingsController, TerminalSettings>
    terminalSettingsProvider = AsyncNotifierProvider<...>(TerminalSettingsController.new);
```

**6.2 — Do not use `autoDispose` or `family` (zero uses); code relies on the
default keep-alive cache.** e.g. the in-memory DEK stays alive precisely because
a plain `Provider` caches it — adding `autoDispose` breaks the biometric session.
```dart
// sensitive_value_store_provider.dart: "Kept alive by the default Provider cache"
```

**6.3 — `ref.watch` only inside `build()` (dependency graph); use `ref.read` in
methods/callbacks and `ref.read(p.notifier)` to call controllers.** A `watch`
in a method creates stray subscriptions.
```dart
Future<void> save(...) { final repo = ref.read(terminalSettingsRepositoryProvider); ... }
```

**6.4 — Wire cross-provider reactions with `ref.listen(...)` inside `build()`;
free resources with `ref.onDispose(...)` inside `build()`.** They then live and
die with the provider.
```dart
ActiveConnectionState build() { ref.onDispose(() { _disposed = true; ... }); return const ...; }
ref.listen<CaptureViewportLeaseService?>(captureViewportLeaseServiceProvider, (prev, next) {...});
```

**6.5 — Ports for testability are `abstract interface class`; concrete impls are
private `_`-classes injected via a provider, with dependencies/`Random`/clocks
supplied through the constructor with a `?? _default`.** The controller never
touches a raw SSH client.
```dart
abstract interface class ActiveLiveTerminalConnectionPort { ... }
final class _RiverpodActiveLiveTerminalConnectionPort implements ActiveLiveTerminalConnectionPort {...}
typedef ActiveTerminalSupervisorClock = DateTime Function();
```

**6.6 — The provider callback parameter is the generic `Ref` (Riverpod 3.x), not
`ProviderRef`/`FutureProviderRef`.**
```dart
Provider<TerminalForegroundService>((Ref ref) => MethodChannelTerminalForegroundService());
```

**6.7 — In an `AsyncNotifier`, re-set state manually with `state =
AsyncData<T>(...)`, and read the current value as `state.value ?? await
repo.load()`.** The uniform update idiom across all AsyncNotifiers.
```dart
final current = state.value ?? await repository.loadSettings();
state = AsyncData<TerminalSettings>(apply(current));
```

**6.8 — Build union states through a private `._({...})` constructor plus named
factory constructors per status; never construct a state "raw".** The per-status
field invariants are guaranteed by the constructors.
```dart
const ActiveConnectionState._({required this.status, ...});
const ActiveConnectionState.connected({required SshExecClient execClient, ...}) : this._(...);
```

---

## 7. Flutter UI & widget lifecycle

**7.1 — `ConsumerStatefulWidget` is the default for screens/stateful widgets;
`ConsumerWidget` only for purely reactive ones; `StatelessWidget` for leaves.**
Any async/lifecycle logic → Stateful.
```dart
class StreamingConsoleScreen extends ConsumerStatefulWidget { ... }
class ConnectionProfilesScreen extends ConsumerWidget { ... } // rare pure-reactive
```

**7.2 — Cache provider dependencies in `initState`; never read `ref` in
`dispose`.** Reading `ref` after deactivation is unsafe in Riverpod 3.x.
```dart
@override void initState() { super.initState(); _controller = ref.read(streamingTerminalProvider.notifier); }
@override void dispose() { unawaited(_controller.disposeSession()); super.dispose(); }
```

**7.3 — After every `await` check `if (!mounted) return;` before `setState` or
touching `context`.** Screens run long SSH/biometric chains; the widget may
unmount. Note the convention is the `mounted` field (`context.mounted` appears
once).
```dart
descriptor = await ref.read(terminalResumeRepositoryProvider).load();
if (!mounted || generation != _unlockGeneration) return;
setState(() { _offeredDescriptor = descriptor; });
```

**7.4 — Guard async widget callbacks with monotonic generation/capability
counters too (`_liveRouteGeneration`, `_unlockGeneration`, ...).** A stale
callback after a route change / reconnect must not apply its effect.
```dart
final int routeGeneration = _liveRouteGeneration;
... await ...; if (!mounted || routeGeneration != _liveRouteGeneration) return;
```

**7.5 — Defer provider mutation triggered from lifecycle/layout into
`addPostFrameCallback`, re-checking `mounted` inside.** You cannot mutate a
provider during build/layout.
```dart
WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _runDeferredWork(); });
```

**7.6 — Use `ref.listenManual(...)` in `initState` for side-effects (navigation,
lock changes); `ref.listen(...)` only inside `build`.**
```dart
ref.listenManual<AppLockState>(appLockProvider, _handleLockChanged, fireImmediately: true);
```

**7.7 — `late final` for controllers created in `initState`; dispose them
symmetrically and store subscriptions in nullable fields.** Controllers are
created once; flags are plain mutable fields.
```dart
late final TerminalController _terminalController; // created in initState
bool _liveKeyboard = false;
_terminalController.dispose(); unawaited(_liveHistoryFailures?.cancel());
```

**7.8 — Take colors/typography from `Theme.of(context).colorScheme` /
`.textTheme`; hardcode `Color(0x...)` only in terminal chrome (floating discs,
ANSI parser).** One theme (`AppTheme.light`, M3, `ColorScheme.fromSeed`).
```dart
final ColorScheme cs = Theme.of(context).colorScheme;
final Color background = isError ? cs.errorContainer : cs.surfaceContainerHighest;
```

**7.9 — Give test-driven widgets a `ValueKey<String>('kebab-case')` and forward
`super.key`.** Tests locate by key.
```dart
FilledButton(key: const ValueKey<String>('compose-send'), ...);
const SessionTree({ ..., super.key });
```

**7.10 — Extract reusable/leaf subtrees into private `const` `StatelessWidget`s;
keep one-off screen chrome in `_buildX()` methods.** A consistent split
(`_SessionTile` is a class; `_buildFloatingTopControls()` is a method).

**7.11 — Model modal sheets as a top-level `showXSheet(...)` + a private `_XSheet`
StatefulWidget, lifted above the keyboard via `viewInsets.bottom`.**
```dart
Future<void> showTerminalComposeSheet({required BuildContext context, ...}) =>
  showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (c) => _TerminalComposeSheet(...));
```

**7.12 — Intercept teardown-before-pop with `PopScope(canPop:...,
onPopInvokedWithResult:...)`, not a bare `Navigator.pop`.** A Live session /
foreground service must close before the real pop.

**7.13 — Read `AsyncValue` in build as `ref.watch(p).value ?? default`, or branch
with `.when(data/error/loading)`; the UI must never crash on loading/error.**
```dart
final commands = ref.watch(quickCommandsProvider).value ?? List.generate(4, (i) => QuickCommand.empty(i + 1));
```

Note: Flutter layout uses `Row`/`Column`/`Expanded`/`Stack`/`SafeArea` freely —
the web-oriented "avoid flex / prefer div over p" guidance does **not** apply
here.

---

## 8. Streams, bytes & parsing

**8.1 — Decode streamed SSH bytes with a chunked UTF-8 decoder that holds a
partial codepoint across chunks; never per-chunk `utf8.decode`.** A multibyte
char splits on a chunk boundary and a naive decode corrupts it.
```dart
_byteSink = const Utf8Decoder(allowMalformed: true).startChunkedConversion(sink); // terminal_stream_bridge.dart
```

**8.2 — Use `utf8.encode` for outbound *data*, `ascii.encode` for control
*protocol* (grid sizes).** The data/protocol split is deliberate.
```dart
ascii.encode('${grid.cols} ${grid.rows}\n'); // tmux_viewport_lease.dart
utf8.encode(text);                            // tmux_commands.dart
```

**8.3 — Parse a delimited line with `split(delimiter)`, reject on
`parts.length != N`, and return `null` if any `int.tryParse` is null — no
partial objects.** Better to skip a row than build a half-valid one.
```dart
if (parts.length != 12 || parts[1].isEmpty) return null; // tmux_parser.dart, _parseFullPaneRow
```

**8.4 — Share the field delimiter as one `static const`
(`TmuxCommands.delimiter = '\t'`); the `-F` format and the parser must read the
same constant.** Otherwise the format and parser drift apart. The TAB is not
arbitrary and must not be "improved" back to printable punctuation: no field the
workspace format requests can carry a TAB, whereas tmux leaves ordinary
punctuation unescaped, so a session or window name could forge a printable
delimiter and silently drop its own row from the UI.

**8.5 — Cache `RegExp` in `static final` fields; never build one in a method on a
hot path.** Regex compilation is expensive during render.
```dart
static final RegExp _csiPattern = RegExp(r'\x1B\[([0-?]*)([ -/]*)([@-~])'); // ansi_parser.dart
```

**8.6 — `StreamController` is always `.broadcast()`; check `!controller.isClosed`
before `add`; close every controller in teardown.** `add` to a closed
controller throws, and subscribers may be absent.
```dart
if (!_failures.isClosed) _failures.add(...); // tmux_live_history_controller.dart
```

**8.7 — Resolve unknown key/name lookups to `null` and fall back, never to
garbage bytes.** Key tables are `const Map`s.
```dart
final parsed = parseTmuxKeyName(name); if (parsed == null) return; // streaming_input_encoder.dart
```

---

## 9. Security-sensitive code

**9.1 — Fail closed: reading requires a valid envelope, writing always encrypts;
no plaintext/legacy read path.** Any non-envelope blob in storage is
compromised/corrupt and must not be read.
```dart
if (!_codec.isEnvelope(raw)) throw const SecretEnvelopeException(kind: ...malformed);
```

**9.2 — Draw all entropy/keys/tokens from `Random.secure()` and assert a minimum
length.** Weak RNG or a short token breaks the whole model.
```dart
static final Random _secureRandom = Random.secure(); // tmux_commands.dart focus owner
if (byteLength < 16) throw const CredentialReferenceException(kind: ...invalidByteLength);
```

**9.3 — Redact secrets by truncation with an anti-leak guard: if the redaction
equals the original, return `[redacted]`.** Naive masking of a short value can
print the secret itself.
```dart
final r = '${v.substring(0,3)}...${v.substring(v.length-3)}';
if (r == v) return '...[redacted]...'; // redaction.dart
```

**9.4 — Never log secrets, terminal output, pasted text, or SSH stdout/stderr.**
There is no `print`/`debugPrint` in `lib/` (both zero). Results carry
`stdoutByteCount`, not the bytes.
```dart
final int stdoutByteCount; // ssh_exec_client.dart — count, not content
```

**9.5 — Shell-quote every interpolated value (`_shellQuote`, single-quote +
escape) and validate tmux ids against `^[$%@][0-9]+$` before use.** Command
injection into tmux is critical.
```dart
static String _shellQuote(String v) => v.isEmpty ? "''" : "'${v.replaceAll("'", "'\"'\"'")}'";
_requireTmuxId(paneId, prefix: '%'); // tmux_commands.dart
```

**9.6 — Keep SSH host-key verification explicit and mandatory; the resolved host
must equal the normalized input; a changed pinned key must fail.**
```dart
if (!targetResult.resolved || targetResult.host != normalizedHost) throw ...targetRejected;
onVerifyHostKey: (...) => decision == HostKeyTrustDecision.accepted; // ssh_connection_lifecycle.dart
```

**9.7 — Read a secret up front in `resolve()`, not inside the SSH handshake
callback; the callback only replays the already-fetched value.** A biometric
prompt mid-protocol breaks the connection.
```dart
final password = await _readRequired(passwordKey);
return SshPasswordAuthOptions(passwordProvider: () => Future<String>.value(password));
```

**9.8 — `toString()` on any secret-bearing model prints presence, not content.**
```dart
String toString() => 'QuickCommand(slot: $slot, hasText: ${text.isNotEmpty})'; // no text
```

---

## 10. Tests

**10.1 — Provider unit tests: `ProviderContainer(overrides: [...])` +
`addTearDown(container.dispose)`; flush microtasks with a local helper.** The
standard unit harness (19 files).
```dart
final container = ProviderContainer(overrides: [deviceAuthenticationProvider.overrideWith((Ref ref) => auth)]);
addTearDown(container.dispose);
Future<void> _flush() => Future<void>.delayed(Duration.zero);
```

**10.2 — Prefer hand-written fakes (`final class _FakeX implements Interface` with
call counters and swappable `Function()?` hooks); use mocktail only for platform
channels.** Manual fakes dominate; mocktail is used in ~3 service tests.
```dart
final class _FakeDeviceAuthentication implements DeviceAuthentication {
  int authenticationCalls = 0;
  Future<DeviceAuthenticationResult> Function()? nextAuthentication;
}
```

**10.3 — Widget tests wrap `ProviderScope(overrides) > MaterialApp >
AppPrivacyGate > screen` and drive via `pumpAndSettle`; `AppPrivacyGate` is
mandatory because the app boots behind biometrics.**
```dart
await tester.pumpWidget(ProviderScope(overrides: [...],
  child: const MaterialApp(home: AppPrivacyGate(child: TmuxWorkspaceScreen()))));
await tester.pumpAndSettle();
```

**10.4 — Drive time with `fakeAsync`, not real delays; inject the clock through
the constructor typedef.** Deterministic timing without wall-clock flakiness.
```dart
fakeAsync((FakeAsync async) { ...; async.elapse(const Duration(seconds: 1)); });
DirectInputStreamController(clock: () => fixedNow); // clock is injectable
```

**10.5 — Keep decision logic pure (no I/O, no `Timer`, no `DateTime.now`) so it is
unit-testable; push side-effects to the edges.** A stated project rule.
```dart
Duration nextInterval() { ... } // adaptive_poll_interval.dart — no I/O, no timers
```

---

## 11. Time (project-specific)

**11.1 — Do not base logic on `DateTime.now()`. Use `Duration` and injected
timeouts for timing; use `DateTime.now()` only as a uniqueness token paired with
a monotonic counter.** Clocks stay out of decisions; a counter (not time alone)
prevents collisions.
```dart
return '$_bufferPrefix$timestamp-$_bufferCounter'; // tmux_commands.dart buffer name
ActiveTerminalSupervisorClock = DateTime Function(); // clock injected for retry-window math
```

---

## 12. Naming

- File name = `snake_case` of its main class; provider files end `_provider.dart`;
  codec files end `_codec.dart`.
- Provider variable → `...Provider`; controller → `...Controller`; state →
  `...State`; typed error → `...Exception`; error enum → `...FailureKind`.
- Ports → `abstract interface class ...Port`; private impls → `_Riverpod...` /
  `_Tmux...` / `_MethodChannel...`.
- Widget test keys → `ValueKey<String>('kebab-case')`.

---

## 13. Traps that bite hardest

- **Forgetting to bump the generation counter** on a route/terminal/reconnect
  change → a stale async callback applies its effect to the *new* session
  (§5.1, §7.4). This is the #1 concurrency bug shape here.
- **Touching `ref` in `dispose`** instead of a cached notifier → crash in
  Riverpod 3.x (§7.2).
- **`setState` after `await` without `mounted`** → exception (§7.3). But note
  some code intentionally updates a field directly (no `setState`) when
  `!mounted` — do not copy that blindly.
- **Dropping the `identical` check** in the in-flight-future idiom → you null out
  someone else's newer operation (§5.2).
- **Adding `autoDispose`/`family`/codegen** → breaks the DEK/session keep-alive
  and diverges from the whole codebase (§6.1, §6.2).
- **`null` in `copyWith` for a nullable field** → cannot clear it; use a sentinel
  or `clearX` flag (§2.3).
- **Leaking detail through an exception `toString()` or a log** → security
  regression (§4.2, §9.4).
- **Interpolating an unquoted/unvalidated value into a tmux command** → injection
  (§9.5).
- **Per-chunk `utf8.decode` of SSH bytes** → corrupted multibyte glyphs (§8.1).
- **Two divergent behaviors on corrupt persisted data** exist on purpose:
  repos holding important data (`HostKeyTrust`, `ConnectionProfile`) throw
  `invalidData`; the one-shot `TerminalResumeRepository.load` self-heals
  (deletes the doc, returns `null`). Do not copy one into the other's context.

---

## Related

- [Flutter Foundation Configuration](./config-flutter-foundation.md) — analyzer/
  dependency baseline these rules assume.
- [SSH Credential Boundaries](./security-ssh-credential-boundaries.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Streaming Terminal](./feature-streaming-terminal.md)
- [Xterm.dart Integration](./integration-xterm.md)
- [Agent Orchestration](./workflow-agent-orchestration.md)
