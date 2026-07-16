import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/secret_envelope_codec.dart';

void main() {
  final List<int> dek = List<int>.generate(32, (int index) => index);

  group('SecretEnvelopeCodec', () {
    test('round trips ascii, multiline PEM, unicode, and empty values',
        () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      const List<String> secrets = <String>[
        'hunter2',
        '-----BEGIN OPENSSH PRIVATE KEY-----\n'
            'b3BlbnNzaC1rZXktdjEAAAAA\n'
            'line-two-with-more-bytes\n'
            '-----END OPENSSH PRIVATE KEY-----\n',
        'пароль-密码-🔐',
        '',
      ];

      for (final String secret in secrets) {
        final String envelope =
            await codec.seal(secret, 'ssh.password.c1', dek);

        expect(codec.isEnvelope(envelope), isTrue);
        expect(envelope, startsWith('tmxk2:'));
        expect(await codec.open(envelope, 'ssh.password.c1', dek), secret);
      }
    });

    test('round trips under empty and delimiter-bearing storage keys',
        () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      // The AAD composition must not break on the prefix delimiter or on
      // non-ascii key material.
      const List<String> storageKeys = <String>[
        '',
        'ssh.password.c1',
        'slot:with:colons-ключ-密钥',
      ];

      for (final String storageKey in storageKeys) {
        final String envelope = await codec.seal('secret', storageKey, dek);
        expect(
          await codec.open(envelope, storageKey, dek),
          'secret',
          reason: 'storage key: "$storageKey"',
        );
      }
    });

    test('produces a fresh nonce so two seals of the same value differ',
        () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();

      final String first = await codec.seal('same-secret', 'ssh.key.c1', dek);
      final String second = await codec.seal('same-secret', 'ssh.key.c1', dek);

      expect(first, isNot(second));
      expect(await codec.open(first, 'ssh.key.c1', dek), 'same-secret');
      expect(await codec.open(second, 'ssh.key.c1', dek), 'same-secret');
    });

    test('open rejects an envelope re-filed under another storage key',
        () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      // Finding 9: same DEK, same plaintext — a blob sealed for one slot must
      // not open when presented as the content of another slot.
      final String envelope =
          await codec.seal('prod-root-password', 'ssh.password.c1', dek);

      expect(
        () => codec.open(envelope, 'ssh.password.c2', dek),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.tampered,
          ),
        ),
      );
    });

    test('isEnvelope distinguishes envelopes from legacy plaintext', () {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();

      expect(codec.isEnvelope('tmxk1:AAAA'), isTrue);
      expect(
        codec.isEnvelope('-----BEGIN OPENSSH PRIVATE KEY-----'),
        isFalse,
      );
      expect(codec.isEnvelope('plain-password'), isFalse);
      expect(codec.isEnvelope(''), isFalse);
    });

    test('open rejects a retired tmxk1 envelope as supersededScheme', () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      // A structurally plausible retired blob; open must not even try GCM.
      final String retired =
          'tmxk1:${base64.encode(List<int>.filled(40, 7))}';

      expect(
        () => codec.open(retired, 'ssh.password.c1', dek),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.supersededScheme,
          ),
        ),
      );
    });

    test('isSupersededScheme flags only the retired scheme', () {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();

      expect(codec.isSupersededScheme('tmxk1:AAAA'), isTrue);
      expect(codec.isSupersededScheme('tmxk2:AAAA'), isFalse);
      expect(codec.isSupersededScheme('plain-password'), isFalse);
      expect(codec.isSupersededScheme(''), isFalse);
    });

    test('open rejects a tampered ciphertext byte as tampered', () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      final String envelope = await codec.seal('sensitive', 'ssh.key.c1', dek);

      final Uint8List body = base64.decode(envelope.substring('tmxk2:'.length));
      // Flip a byte inside the ciphertext/MAC region (past the 12-byte nonce).
      body[body.length - 1] = body[body.length - 1] ^ 0x01;
      final String tampered = 'tmxk2:${base64.encode(body)}';

      expect(
        () => codec.open(tampered, 'ssh.key.c1', dek),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.tampered,
          ),
        ),
      );
    });

    test('open rejects a wrong DEK as tampered', () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();
      final String envelope = await codec.seal('sensitive', 'ssh.key.c1', dek);
      final List<int> wrongDek =
          List<int>.generate(32, (int index) => index + 1);

      expect(
        () => codec.open(envelope, 'ssh.key.c1', wrongDek),
        throwsA(
          isA<SecretEnvelopeException>().having(
            (SecretEnvelopeException error) => error.kind,
            'kind',
            SecretEnvelopeFailureKind.tampered,
          ),
        ),
      );
    });

    test('open rejects non-envelope, bad base64, and truncated blobs',
        () async {
      final SecretEnvelopeCodec codec = SecretEnvelopeCodec();

      for (final String malformed in <String>[
        'not-an-envelope',
        'tmxk2:not*valid*base64',
        'tmxk2:${base64.encode(<int>[1, 2, 3])}',
      ]) {
        expect(
          () => codec.open(malformed, 'ssh.key.c1', dek),
          throwsA(
            isA<SecretEnvelopeException>().having(
              (SecretEnvelopeException error) => error.kind,
              'kind',
              SecretEnvelopeFailureKind.malformed,
            ),
          ),
          reason: malformed,
        );
      }
    });

    test('exception string does not leak the secret', () async {
      final SecretEnvelopeException error = SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.tampered,
      );

      expect(error.toString(), contains('tampered'));
    });
  });
}
