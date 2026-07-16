import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    MethodChannelBiometricKey.channelName,
  );

  late List<MethodCall> calls;

  void setHandler(Future<Object?> Function(MethodCall call)? handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  MethodChannelBiometricKey createFacade({
    Duration timeout = const Duration(seconds: 60),
  }) {
    return MethodChannelBiometricKey(
      channel: channel,
      operationTimeout: timeout,
    );
  }

  setUp(() {
    calls = <MethodCall>[];
  });

  tearDown(() {
    setHandler(null);
  });

  test('status maps the native available string', () async {
    setHandler((MethodCall call) async {
      calls.add(call);
      return 'available';
    });

    expect(await createFacade().status(), BiometricKeyAvailability.available);
    expect(calls.single.method, 'status');
  });

  test('status maps anything else to unavailable', () async {
    setHandler((MethodCall call) async => 'unavailable');

    expect(await createFacade().status(), BiometricKeyAvailability.unavailable);
  });

  test('probe maps each native status string to the probe enum', () async {
    const Map<String, BiometricKeyProbe> mapping = <String, BiometricKeyProbe>{
      'valid': BiometricKeyProbe.valid,
      'invalidated': BiometricKeyProbe.invalidated,
      'missing': BiometricKeyProbe.missing,
      'unavailable': BiometricKeyProbe.unavailable,
      // Anything unrecognized fails safe to unavailable (destroy nothing).
      'something_new': BiometricKeyProbe.unavailable,
    };

    for (final MapEntry<String, BiometricKeyProbe> entry in mapping.entries) {
      setHandler((MethodCall call) async {
        calls.add(call);
        return entry.key;
      });

      expect(
        await createFacade().probe(),
        entry.value,
        reason: entry.key,
      );
    }
    expect(calls.map((MethodCall call) => call.method).toSet(), <String>{
      'probeCredentialKey',
    });
  });

  test('probe fails safe to unavailable on a null reply', () async {
    setHandler((MethodCall call) async => null);

    expect(await createFacade().probe(), BiometricKeyProbe.unavailable);
  });

  test('probe fails safe to unavailable on a platform error', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'unavailable');
    });

    expect(await createFacade().probe(), BiometricKeyProbe.unavailable);
  });

  test('probe fails safe to unavailable when the plugin is missing', () async {
    setHandler(null);

    expect(await createFacade().probe(), BiometricKeyProbe.unavailable);
  });

  test('wrap and unwrap forward the byte payload and return the reply',
      () async {
    final Uint8List wrapped = Uint8List.fromList(<int>[9, 8, 7]);
    final Uint8List unwrapped = Uint8List.fromList(<int>[1, 2, 3, 4]);
    setHandler((MethodCall call) async {
      calls.add(call);
      return call.method == 'wrap' ? wrapped : unwrapped;
    });
    final MethodChannelBiometricKey facade = createFacade();

    final Uint8List wrapResult = await facade.wrap(
      Uint8List.fromList(<int>[5, 6]),
    );
    final Uint8List unwrapResult = await facade.unwrap(
      Uint8List.fromList(<int>[7, 8]),
    );

    expect(wrapResult, wrapped);
    expect(unwrapResult, unwrapped);
    expect(calls[0].method, 'wrap');
    expect(calls[0].arguments, Uint8List.fromList(<int>[5, 6]));
    expect(calls[1].method, 'unwrap');
    expect(calls[1].arguments, Uint8List.fromList(<int>[7, 8]));
  });

  test('deleteKey invokes the native method with no argument', () async {
    setHandler((MethodCall call) async {
      calls.add(call);
      return null;
    });

    await createFacade().deleteKey();

    expect(calls.single.method, 'deleteKey');
    expect(calls.single.arguments, isNull);
  });

  test('maps each native error code to the matching failure kind', () async {
    const Map<String, BiometricKeyFailureKind> mapping =
        <String, BiometricKeyFailureKind>{
      'auth_canceled': BiometricKeyFailureKind.canceled,
      'auth_failed': BiometricKeyFailureKind.authFailed,
      'foreground_required': BiometricKeyFailureKind.foregroundRequired,
      'key_invalidated': BiometricKeyFailureKind.invalidated,
      'key_missing': BiometricKeyFailureKind.missing,
      'unavailable': BiometricKeyFailureKind.unavailable,
      'something_new': BiometricKeyFailureKind.unknown,
    };

    for (final MapEntry<String, BiometricKeyFailureKind> entry
        in mapping.entries) {
      setHandler((MethodCall call) async {
        throw PlatformException(code: entry.key);
      });
      final MethodChannelBiometricKey facade = createFacade();

      await expectLater(
        facade.wrap(Uint8List.fromList(<int>[1])),
        throwsA(
          isA<BiometricKeyException>().having(
            (BiometricKeyException error) => error.kind,
            'kind',
            entry.value,
          ),
        ),
        reason: entry.key,
      );
    }
  });

  test('wrap maps auth_in_progress to unavailable', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'auth_in_progress');
    });

    await expectLater(
      createFacade().wrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.unavailable,
        ),
      ),
    );
  });

  test('unwrap maps auth_in_progress to unavailable', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'auth_in_progress');
    });

    await expectLater(
      createFacade().unwrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.unavailable,
        ),
      ),
    );
  });

  // key_missing crosses the channel only from the native unwrap path, so pin
  // the unwrap mapping explicitly on top of the wrap-based mapping sweep.
  test('unwrap maps key_missing to missing', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'key_missing');
    });

    await expectLater(
      createFacade().unwrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.missing,
        ),
      ),
    );
  });

  test('an unrelated unknown code is not swept into the busy mapping',
      () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'auth_in_progress_but_not_really');
    });

    await expectLater(
      createFacade().wrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.unknown,
        ),
      ),
    );
  });

  test('a near-miss key_missing code maps to unknown, not missing', () async {
    setHandler((MethodCall call) async {
      throw PlatformException(code: 'key_missing_but_not_really');
    });

    await expectLater(
      createFacade().wrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.unknown,
        ),
      ),
    );
  });

  // Covers the Dart facade only: it holds no single-flight state of its own, so
  // an auth_failed reply leaves nothing behind that could fail the next call.
  // The native release-on-launch-failure contract this mirrors is pinned in
  // android/app/src/test/kotlin/.../BiometricPromptCoordinatorTest.kt — the mock
  // handler here decides both outcomes, so this test cannot observe Kotlin state.
  test('a failed wrap leaves no state behind in the facade', () async {
    final Uint8List wrapped = Uint8List.fromList(<int>[4, 2]);
    setHandler((MethodCall call) async {
      calls.add(call);
      if (calls.length == 1) {
        throw PlatformException(code: 'auth_failed');
      }
      return wrapped;
    });
    final MethodChannelBiometricKey facade = createFacade();

    await expectLater(
      facade.wrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.authFailed,
        ),
      ),
    );

    expect(await facade.wrap(Uint8List.fromList(<int>[1])), wrapped);
    expect(calls.length, 2);
  });

  test('wrap throws timeout when the native reply never arrives', () async {
    final Completer<Object?> never = Completer<Object?>();
    setHandler((MethodCall call) => never.future);
    final MethodChannelBiometricKey facade = createFacade(
      timeout: const Duration(milliseconds: 20),
    );

    await expectLater(
      facade.wrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.timeout,
        ),
      ),
    );
  });

  test('missing plugin yields unavailable status and unavailable crypto',
      () async {
    setHandler(null);
    final MethodChannelBiometricKey facade = createFacade();

    expect(await facade.status(), BiometricKeyAvailability.unavailable);
    await expectLater(
      facade.wrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.unavailable,
        ),
      ),
    );
    await expectLater(
      facade.unwrap(Uint8List.fromList(<int>[1])),
      throwsA(
        isA<BiometricKeyException>().having(
          (BiometricKeyException error) => error.kind,
          'kind',
          BiometricKeyFailureKind.unavailable,
        ),
      ),
    );
  });
}
