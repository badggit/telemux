import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/services/security/terminal_resume_descriptor_codec.dart';

void main() {
  const JsonTerminalResumeDescriptorCodec codec =
      JsonTerminalResumeDescriptorCodec();
  final TerminalResumeDescriptor descriptor = TerminalResumeDescriptor(
    profileReference: 'connection-opaque-42',
    sessionId: r'$0',
    paneId: '%3',
  );

  group('JsonTerminalResumeDescriptorCodec', () {
    test('round-trips exactly the minimal v1 Live descriptor', () {
      final String encoded = codec.encode(descriptor);
      final Map<String, Object?> document = _jsonMap(encoded);

      expect(codec.decode(encoded), descriptor);
      expect(document.keys.toSet(), <String>{
        'version',
        'profileReference',
        'sessionId',
        'paneId',
        'mode',
        'unfinished',
      });
      expect(document['version'], TerminalResumeDescriptor.currentVersion);
      expect(document['mode'], 'livePane');
      expect(document['unfinished'], isTrue);
    });

    test('never encodes terminal, host, or display metadata', () {
      final String encoded = codec.encode(descriptor);

      expect(encoded, isNot(contains('output-secret-marker')));
      expect(encoded, isNot(contains('scrollback-secret-marker')));
      expect(encoded, isNot(contains('command-secret-marker')));
      expect(encoded, isNot(contains('input-secret-marker')));
      expect(encoded, isNot(contains('host-secret-marker')));
      expect(encoded, isNot(contains('username-secret-marker')));
      expect(encoded, isNot(contains('session-label-secret-marker')));
      expect(encoded, isNot(contains('window-layout-secret-marker')));
    });

    test('rejects malformed JSON without leaking its contents', () {
      const String encoded = '{not-json-output-secret-marker}';

      final TerminalResumeDescriptorCodecException error = _captureCodecFailure(
        () => codec.decode(encoded),
      );

      expect(
        error.kind,
        TerminalResumeDescriptorCodecFailureKind.malformedJson,
      );
      _expectSanitized(error);
    });

    test('rejects unknown versions and incomplete documents', () {
      final TerminalResumeDescriptorCodecException futureVersion =
          _captureCodecFailure(
            () => codec.decode(
              '{"version":2,"profileReference":"connection-opaque-42",'
              r'"sessionId":"$0","paneId":"%3",'
              '"mode":"livePane","unfinished":true}',
            ),
          );
      final TerminalResumeDescriptorCodecException missingField =
          _captureCodecFailure(
            () => codec.decode(
              '{"version":1,"profileReference":"connection-opaque-42",'
              r'"sessionId":"$0","paneId":"%3","mode":"livePane"}',
            ),
          );

      expect(
        futureVersion.kind,
        TerminalResumeDescriptorCodecFailureKind.unsupportedVersion,
      );
      expect(
        missingField.kind,
        TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    });

    test('rejects noncanonical ids and unknown fields fail closed', () {
      final TerminalResumeDescriptorCodecException noncanonical =
          _captureCodecFailure(
            () => codec.decode(
              '{"version":1,"profileReference":"connection-opaque-42",'
              '"sessionId":"session-name","paneId":"%3",'
              '"mode":"livePane","unfinished":true}',
            ),
          );
      final TerminalResumeDescriptorCodecException unknownField =
          _captureCodecFailure(
            () => codec.decode(
              '{"version":1,"profileReference":"connection-opaque-42",'
              r'"sessionId":"$0","paneId":"%3",'
              '"mode":"livePane","unfinished":true,'
              '"output":"output-secret-marker"}',
            ),
          );

      expect(
        noncanonical.kind,
        TerminalResumeDescriptorCodecFailureKind.invalidDescriptor,
      );
      expect(
        unknownField.kind,
        TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    });
  });
}

Map<String, Object?> _jsonMap(String encoded) {
  final Object? value = jsonDecode(encoded);
  if (value is! Map<String, Object?>) {
    fail('Expected a JSON object');
  }

  return value;
}

TerminalResumeDescriptorCodecException _captureCodecFailure(
  TerminalResumeDescriptor Function() operation,
) {
  try {
    operation();
  } on TerminalResumeDescriptorCodecException catch (error) {
    return error;
  }

  fail('Expected TerminalResumeDescriptorCodecException');
}

void _expectSanitized(TerminalResumeDescriptorCodecException error) {
  expect(error.toString(), isNot(contains('output-secret-marker')));
}
