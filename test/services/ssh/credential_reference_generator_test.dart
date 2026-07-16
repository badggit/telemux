import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';

void main() {
  group('CredentialReferenceGenerator', () {
    test('generates password references with the TeleMux prefix', () {
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: _fixedEntropy,
      );

      final String reference = generator.generatePasswordReference();
      final String expectedToken = base64Url
          .encode(_fixedEntropy(generator.byteLength))
          .replaceAll('=', '');

      expect(
        reference,
        '$telemuxPasswordCredentialReferencePrefix.$expectedToken',
      );
    });

    test('generates private-key references with the TeleMux prefix', () {
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: _fixedEntropy,
      );

      final String reference = generator.generatePrivateKeyReference();
      final String expectedToken = base64Url
          .encode(_fixedEntropy(generator.byteLength))
          .replaceAll('=', '');

      expect(
        reference,
        '$telemuxPrivateKeyCredentialReferencePrefix.$expectedToken',
      );
      expect(generator.isPrivateKeyReference(reference), isTrue);
      expect(generator.isPasswordReference(reference), isFalse);
    });

    test('derives passphrase references from private-key references', () {
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: _fixedEntropy,
      );
      final String privateKeyReference =
          generator.generatePrivateKeyReference();
      final String token = privateKeyReference
          .split('$telemuxPrivateKeyCredentialReferencePrefix.')
          .last;

      final String passphraseReference =
          generator.derivePrivateKeyPassphraseReference(privateKeyReference);

      expect(
        passphraseReference,
        '$telemuxPrivateKeyPassphraseCredentialReferencePrefix.$token',
      );
      expect(
        passphraseReference,
        isNot(contains(telemuxPrivateKeyCredentialReferencePrefix)),
      );
    });

    test('rejects invalid private-key references during passphrase derivation',
        () {
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: _fixedEntropy,
      );

      for (final String reference in <String>[
        '',
        'host.local',
        '$telemuxPasswordCredentialReferencePrefix.token',
        '$telemuxPrivateKeyCredentialReferencePrefix.',
      ]) {
        expect(
          () => generator.derivePrivateKeyPassphraseReference(reference),
          throwsA(
            isA<CredentialReferenceException>().having(
              (CredentialReferenceException error) => error.kind,
              'kind',
              CredentialReferenceFailureKind.invalidReference,
            ),
          ),
        );
      }
    });

    test('does not include profile metadata in generated references', () {
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: _fixedEntropy,
      );
      final List<String> references = <String>[
        generator.generatePasswordReference(),
        generator.generatePrivateKeyReference(),
        generator.derivePrivateKeyPassphraseReference(
          generator.generatePrivateKeyReference(),
        ),
      ];

      for (final String sensitiveValue in <String>[
        'MacBook',
        'teleuser',
        'host.local',
        '192.168.1.20',
        'profile-1',
        'fingerprint',
      ]) {
        for (final String reference in references) {
          expect(reference, isNot(contains(sensitiveValue)));
        }
      }
    });

    test('uses fresh entropy for each reference', () {
      final _CountingEntropy entropy = _CountingEntropy();
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: entropy.nextBytes,
      );

      final String firstReference = generator.generatePasswordReference();
      final String secondReference = generator.generatePasswordReference();

      expect(firstReference, isNot(secondReference));
      expect(entropy.calls, 2);
    });

    test('uses fresh entropy for private-key references', () {
      final _CountingEntropy entropy = _CountingEntropy();
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: entropy.nextBytes,
      );

      final String firstReference = generator.generatePrivateKeyReference();
      final String secondReference = generator.generatePrivateKeyReference();

      expect(firstReference, isNot(secondReference));
      expect(entropy.calls, 2);
    });

    test('rejects short byte lengths and wrong entropy lengths', () {
      final CredentialReferenceGenerator shortGenerator =
          CredentialReferenceGenerator(
        byteLength: 8,
        entropySource: _fixedEntropy,
      );
      expect(
        shortGenerator.generatePasswordReference,
        throwsA(
          isA<CredentialReferenceException>().having(
            (CredentialReferenceException error) => error.kind,
            'kind',
            CredentialReferenceFailureKind.invalidByteLength,
          ),
        ),
      );

      final CredentialReferenceGenerator wrongLengthGenerator =
          CredentialReferenceGenerator(
        entropySource: (int byteLength) => <int>[1, 2, 3],
      );
      expect(
        wrongLengthGenerator.generatePasswordReference,
        throwsA(
          isA<CredentialReferenceException>().having(
            (CredentialReferenceException error) => error.kind,
            'kind',
            CredentialReferenceFailureKind.invalidEntropyLength,
          ),
        ),
      );
    });

    test('keeps reference exceptions sanitized', () {
      final CredentialReferenceGenerator generator =
          CredentialReferenceGenerator(
        entropySource: _fixedEntropy,
      );

      final Object error = _captureReferenceFailure(
        () => generator.derivePrivateKeyPassphraseReference('host.local'),
      );

      expect(error.toString(), isNot(contains('host.local')));
      expect(error.toString(), isNot(contains('private_key')));
      expect(error.toString(), isNot(contains('password')));
    });
  });
}

List<int> _fixedEntropy(int byteLength) {
  return List<int>.generate(byteLength, (int index) {
    return index + 1;
  }, growable: false);
}

final class _CountingEntropy {
  int calls = 0;

  List<int> nextBytes(int byteLength) {
    calls += 1;

    return List<int>.filled(byteLength, calls, growable: false);
  }
}

Object _captureReferenceFailure(void Function() callback) {
  try {
    callback();
  } on CredentialReferenceException catch (error) {
    return error;
  }

  fail('Expected CredentialReferenceException');
}
