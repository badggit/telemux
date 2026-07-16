import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/host_key_trust_codec.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';

void main() {
  group('JsonHostKeyTrustCodec', () {
    test('round trips normalized host key pins', () {
      const JsonHostKeyTrustCodec codec = JsonHostKeyTrustCodec();
      final List<HostKeyPin> pins = <HostKeyPin>[
        const HostKeyPin(
          host: 'HOST.local ',
          port: 22,
          keyType: 'SSH-ED25519',
          fingerprint: ' SHA256:first ',
        ),
        HostKeyPin.normalized(
          host: '192.168.1.20',
          port: 2222,
          keyType: 'rsa-sha2-512',
          fingerprint: 'SHA256:second',
        ),
      ];

      final String encoded = codec.encodePins(pins);
      final List<HostKeyPin> decoded = codec.decodePins(encoded);

      expect(decoded, hasLength(2));
      expect(decoded.first.host, 'host.local');
      expect(decoded.first.port, 22);
      expect(decoded.first.keyType, 'ssh-ed25519');
      expect(decoded.first.fingerprint, 'SHA256:first');
      expect(decoded.last.host, '192.168.1.20');
      expect(decoded.last.port, 2222);
      expect(decoded.last.keyType, 'rsa-sha2-512');
      expect(decoded.last.fingerprint, 'SHA256:second');
    });

    test('rejects malformed documents', () {
      const JsonHostKeyTrustCodec codec = JsonHostKeyTrustCodec();

      expect(
        () => codec.decodePins('not json for host.local SHA256:first'),
        throwsA(
          isA<HostKeyTrustCodecException>().having(
            (HostKeyTrustCodecException error) => error.kind,
            'kind',
            HostKeyTrustCodecFailureKind.malformedData,
          ),
        ),
      );
    });

    test('rejects unsupported versions', () {
      const JsonHostKeyTrustCodec codec = JsonHostKeyTrustCodec();

      expect(
        () => codec.decodePins('{"version":2,"pins":[]}'),
        throwsA(
          isA<HostKeyTrustCodecException>().having(
            (HostKeyTrustCodecException error) => error.kind,
            'kind',
            HostKeyTrustCodecFailureKind.unsupportedVersion,
          ),
        ),
      );
    });

    test('rejects invalid pin fields', () {
      const JsonHostKeyTrustCodec codec = JsonHostKeyTrustCodec();

      expect(
        () => codec.decodePins(
          '{"version":1,"pins":[{"host":"host.local",'
          '"port":0,"keyType":"ssh-ed25519",'
          '"fingerprint":"SHA256:first"}]}',
        ),
        throwsA(
          isA<HostKeyTrustCodecException>().having(
            (HostKeyTrustCodecException error) => error.kind,
            'kind',
            HostKeyTrustCodecFailureKind.malformedData,
          ),
        ),
      );
    });

    test('keeps exception strings sanitized', () {
      const JsonHostKeyTrustCodec codec = JsonHostKeyTrustCodec();

      try {
        codec.decodePins('host.local SHA256:first');
      } on HostKeyTrustCodecException catch (error) {
        final String message = error.toString();

        expect(message, contains('malformedData'));
        expect(message, isNot(contains('host.local')));
        expect(message, isNot(contains('SHA256:first')));
        return;
      }

      fail('Expected HostKeyTrustCodecException');
    });
  });
}
