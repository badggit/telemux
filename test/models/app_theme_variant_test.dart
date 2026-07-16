import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/app_theme_variant.dart';

void main() {
  group('AppThemeVariant', () {
    test('maps each known storage value back to its variant', () {
      expect(AppThemeVariant.fromStorageValue('dark'), AppThemeVariant.dark);
      expect(AppThemeVariant.fromStorageValue('light'), AppThemeVariant.light);
      expect(AppThemeVariant.fromStorageValue('pink'), AppThemeVariant.pink);
    });

    test('falls back to dark for null or unknown values', () {
      expect(AppThemeVariant.fromStorageValue(null), AppThemeVariant.dark);
      expect(AppThemeVariant.fromStorageValue('garbage'), AppThemeVariant.dark);
      expect(AppThemeVariant.fromStorageValue(''), AppThemeVariant.dark);
    });

    test('defaults to dark', () {
      expect(AppThemeVariant.defaultVariant, AppThemeVariant.dark);
    });

    test('exposes stable, distinct storage values', () {
      expect(AppThemeVariant.dark.storageValue, 'dark');
      expect(AppThemeVariant.light.storageValue, 'light');
      expect(AppThemeVariant.pink.storageValue, 'pink');
    });

    test('exposes the theme labels', () {
      expect(AppThemeVariant.dark.label, 'Dark');
      expect(AppThemeVariant.light.label, 'Light');
      expect(AppThemeVariant.pink.label, 'Pink');
    });
  });
}
