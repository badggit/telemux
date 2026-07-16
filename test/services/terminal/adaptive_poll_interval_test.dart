import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/adaptive_poll_interval.dart';

void main() {
  group('AdaptivePollInterval', () {
    test('applies the default fast/idle/fastTicksAfterActivity values', () {
      final AdaptivePollInterval interval = AdaptivePollInterval();

      expect(interval.fast, const Duration(milliseconds: 250));
      expect(interval.idle, const Duration(milliseconds: 1000));
      expect(interval.fastTicksAfterActivity, 8);
    });

    test('honours explicitly provided values', () {
      final AdaptivePollInterval interval = AdaptivePollInterval(
        fast: const Duration(milliseconds: 100),
        idle: const Duration(milliseconds: 500),
        fastTicksAfterActivity: 3,
      );

      expect(interval.fast, const Duration(milliseconds: 100));
      expect(interval.idle, const Duration(milliseconds: 500));
      expect(interval.fastTicksAfterActivity, 3);
    });

    // Happy path: an untouched helper is cheap and stays idle.
    test('returns idle when there has been no activity', () {
      final AdaptivePollInterval interval = AdaptivePollInterval();

      expect(interval.nextInterval(), interval.idle);
      expect(interval.nextInterval(), interval.idle);
    });

    // Edge: activity arms exactly N fast ticks, then decays to idle.
    test('returns fast for the first N ticks after activity, then idle', () {
      final AdaptivePollInterval interval = AdaptivePollInterval(
        fast: const Duration(milliseconds: 250),
        idle: const Duration(milliseconds: 1000),
        fastTicksAfterActivity: 8,
      );

      interval.markActivity();

      for (int tick = 0; tick < interval.fastTicksAfterActivity; tick++) {
        expect(
          interval.nextInterval(),
          interval.fast,
          reason: 'tick $tick should still be within the fast window',
        );
      }

      expect(interval.nextInterval(), interval.idle);
      expect(interval.nextInterval(), interval.idle);
    });

    // Boundary: activity mid-decay must re-arm the full fast window.
    test('re-arms the full fast window when activity happens mid-decay', () {
      final AdaptivePollInterval interval = AdaptivePollInterval(
        fastTicksAfterActivity: 4,
      );

      interval.markActivity();

      // Consume part of the fast window.
      expect(interval.nextInterval(), interval.fast);
      expect(interval.nextInterval(), interval.fast);

      // Fresh activity resets the counter back to N.
      interval.markActivity();

      for (int tick = 0; tick < interval.fastTicksAfterActivity; tick++) {
        expect(interval.nextInterval(), interval.fast);
      }

      expect(interval.nextInterval(), interval.idle);
    });
  });
}
