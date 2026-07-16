import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';

void main() {
  group('HostKeyTrustStore', () {
    test('returns needs approval for an unknown host key', () {
      final HostKeyTrustStore store = HostKeyTrustStore();

      final HostKeyTrustDecision decision = store.check(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );

      expect(decision, HostKeyTrustDecision.needsApproval);
    });

    test('stores an accepted unknown host key', () {
      final HostKeyTrustStore store = HostKeyTrustStore();

      final HostKeyAcceptResult acceptResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );

      final HostKeyTrustDecision decision = store.check(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );

      expect(acceptResult, HostKeyAcceptResult.stored);
      expect(decision, HostKeyTrustDecision.accepted);
      expect(store.pins, hasLength(1));
      expect(store.pins.single.host, 'host.local');
      expect(store.pins.single.port, 22);
      expect(store.pins.single.keyType, 'ssh-ed25519');
      expect(store.pins.single.fingerprint, 'SHA256:first');
    });

    test('accepting the same host key is idempotent', () {
      final HostKeyTrustStore store = HostKeyTrustStore();

      final HostKeyAcceptResult firstResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );
      final HostKeyAcceptResult secondResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );

      expect(firstResult, HostKeyAcceptResult.stored);
      expect(secondResult, HostKeyAcceptResult.alreadyTrusted);
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );
    });

    test('rejects a different accepted fingerprint without overwriting the pin',
        () {
      final HostKeyTrustStore store = HostKeyTrustStore();

      final HostKeyAcceptResult firstResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );
      final HostKeyAcceptResult secondResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:second',
      );

      expect(firstResult, HostKeyAcceptResult.stored);
      expect(secondResult, HostKeyAcceptResult.rejected);
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:second',
        ),
        HostKeyTrustDecision.rejected,
      );
    });

    test('rejects a mismatched fingerprint without overwriting the pin', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        );

      final HostKeyTrustDecision mismatchDecision = store.check(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:second',
      );
      final HostKeyTrustDecision originalDecision = store.check(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );

      expect(mismatchDecision, HostKeyTrustDecision.rejected);
      expect(originalDecision, HostKeyTrustDecision.accepted);
    });

    test('keeps host and port pins separate', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        );

      expect(
        store.check(
          host: 'other.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.needsApproval,
      );
      expect(
        store.check(
          host: 'host.local',
          port: 2222,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.needsApproval,
      );
    });

    test('normalizes host and key type casing', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'HOST.local',
          port: 22,
          keyType: 'SSH-ED25519',
          fingerprint: 'SHA256:first',
        );

      final HostKeyTrustDecision decision = store.check(
        host: 'host.LOCAL',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:first',
      );

      expect(decision, HostKeyTrustDecision.accepted);
    });

    test('accepts a pinned fingerprint presented under an aliased key type', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-rsa',
          fingerprint: 'SHA256:first',
        );

      final HostKeyTrustDecision decision = store.check(
        host: 'host.local',
        port: 22,
        keyType: 'rsa-sha2-512',
        fingerprint: 'SHA256:first',
      );

      expect(decision, HostKeyTrustDecision.accepted);
    });

    test('rejects a new fingerprint presented under a never seen key type', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-rsa',
          fingerprint: 'SHA256:first',
        );

      final HostKeyTrustDecision decision = store.check(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:attacker',
      );

      expect(decision, HostKeyTrustDecision.rejected);
    });

    test('accept mirrors check for a new key type on a pinned host', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-rsa',
          fingerprint: 'SHA256:first',
        );

      final HostKeyAcceptResult attackerResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:attacker',
      );

      expect(attackerResult, HostKeyAcceptResult.rejected);
      expect(store.pins, hasLength(1));
      expect(store.pins.single.keyType, 'ssh-rsa');

      final HostKeyAcceptResult aliasResult = store.accept(
        host: 'host.local',
        port: 22,
        keyType: 'rsa-sha2-256',
        fingerprint: 'SHA256:first',
      );

      expect(aliasResult, HostKeyAcceptResult.alreadyTrusted);
      expect(store.pins, hasLength(1));
      expect(store.pins.single.keyType, 'ssh-rsa');
    });

    test('canonicalizes awkward host spellings on accept and check', () {
      final HostKeyTrustStore store = HostKeyTrustStore()
        ..accept(
          host: 'HOST.local.',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        );

      expect(store.pins.single.host, 'host.local');
      expect(
        store.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );

      final HostKeyTrustStore reversed = HostKeyTrustStore()
        ..accept(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        );

      expect(
        reversed.check(
          host: 'HOST.local.',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:first',
        ),
        HostKeyTrustDecision.accepted,
      );
    });

    test('canonicalizeHost normalizes a resolvable host candidate', () {
      expect(
        HostKeyTrustStore.canonicalizeHost('SHELL.example.net.'),
        'shell.example.net',
      );
    });

    test('canonicalizeHost falls back to trim and lowercase', () {
      expect(HostKeyTrustStore.canonicalizeHost('  NOT a host!! '), 'not a host!!');
    });

    group('restore', () {
      test('keeps the earlier record when canonical pins collide', () {
        final HostKeyTrustStore store = HostKeyTrustStore.restore(
          const <HostKeyPin>[
            HostKeyPin(
              host: 'host.local.',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:second',
            ),
          ],
        );

        expect(store.pins, hasLength(1));
        expect(store.pins.single.host, 'host.local');
        expect(store.pins.single.fingerprint, 'SHA256:first');
        expect(
          store.check(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:first',
          ),
          HostKeyTrustDecision.accepted,
        );
        expect(
          store.check(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:second',
          ),
          HostKeyTrustDecision.rejected,
        );
      });

      test('keeps the earlier record in the mirrored record order', () {
        final HostKeyTrustStore store = HostKeyTrustStore.restore(
          const <HostKeyPin>[
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:second',
            ),
            HostKeyPin(
              host: 'host.local.',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
          ],
        );

        expect(store.pins, hasLength(1));
        expect(store.pins.single.fingerprint, 'SHA256:second');
      });

      test('keeps every key type of a multi key host live', () {
        final HostKeyTrustStore store = HostKeyTrustStore.restore(
          const <HostKeyPin>[
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-rsa',
              fingerprint: 'SHA256:second',
            ),
          ],
        );

        expect(store.pins, hasLength(2));
        expect(
          store.check(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:first',
          ),
          HostKeyTrustDecision.accepted,
        );
        expect(
          store.check(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:second',
          ),
          HostKeyTrustDecision.accepted,
        );
      });

      test('dedupes an exact duplicate record', () {
        final HostKeyTrustStore store = HostKeyTrustStore.restore(
          const <HostKeyPin>[
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
          ],
        );

        expect(store.pins, hasLength(1));
      });

      test('never throws on unnormalizable or empty records', () {
        final HostKeyTrustStore store = HostKeyTrustStore.restore(
          const <HostKeyPin>[
            HostKeyPin(
              host: 'not a host!!',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
            HostKeyPin(
              host: '',
              port: 0,
              keyType: '',
              fingerprint: '',
            ),
            HostKeyPin(
              host: 'ssh://host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:second',
            ),
          ],
        );

        expect(store.pins, hasLength(3));
        expect(HostKeyTrustStore.restore(const <HostKeyPin>[]).pins, isEmpty);
      });
    });

    group('removeTarget', () {
      test('restores first use behavior for the removed host only', () {
        final HostKeyTrustStore store = HostKeyTrustStore()
          ..accept(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:first',
          )
          ..accept(
            host: 'other.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:second',
          );

        final bool removed = store.removeTarget(host: 'host.local', port: 22);

        expect(removed, isTrue);
        expect(
          store.check(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:first',
          ),
          HostKeyTrustDecision.needsApproval,
        );
        expect(
          store.check(
            host: 'other.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:second',
          ),
          HostKeyTrustDecision.accepted,
        );
      });

      test('returns false for an unknown target', () {
        final HostKeyTrustStore store = HostKeyTrustStore()
          ..accept(
            host: 'host.local',
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:first',
          );

        expect(store.removeTarget(host: 'unknown.local', port: 22), isFalse);
        expect(store.removeTarget(host: 'host.local', port: 2222), isFalse);
        expect(store.pins, hasLength(1));
      });

      test('removes every pin of the canonical target', () {
        final HostKeyTrustStore store = HostKeyTrustStore.restore(
          const <HostKeyPin>[
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:first',
            ),
            HostKeyPin(
              host: 'host.local',
              port: 22,
              keyType: 'ssh-rsa',
              fingerprint: 'SHA256:second',
            ),
          ],
        );

        final bool removed = store.removeTarget(host: 'HOST.local.', port: 22);

        expect(removed, isTrue);
        expect(store.pins, isEmpty);
      });
    });
  });
}
