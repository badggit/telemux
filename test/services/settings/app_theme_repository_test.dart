import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/app_theme_variant.dart';
import 'package:telemux/services/settings/app_theme_repository.dart';

void main() {
  group('SharedPreferencesAppThemeRepository', () {
    test('saves and loads the selected variant', () async {
      final _FakeAppThemeStore store = _FakeAppThemeStore();
      final SharedPreferencesAppThemeRepository repository =
          SharedPreferencesAppThemeRepository(store: store);

      await repository.saveThemeVariant(AppThemeVariant.pink);

      expect(
        store.values[SharedPreferencesAppThemeRepository.themeVariantKey],
        AppThemeVariant.pink.storageValue,
      );
      expect(await repository.loadThemeVariant(), AppThemeVariant.pink);
    });

    test('missing value defaults to dark', () async {
      final SharedPreferencesAppThemeRepository repository =
          SharedPreferencesAppThemeRepository(store: _FakeAppThemeStore());

      expect(await repository.loadThemeVariant(), AppThemeVariant.dark);
    });

    test('invalid stored value defaults to dark', () async {
      final _FakeAppThemeStore store = _FakeAppThemeStore(
        values: <String, String>{
          SharedPreferencesAppThemeRepository.themeVariantKey: 'invalid',
        },
      );
      final SharedPreferencesAppThemeRepository repository =
          SharedPreferencesAppThemeRepository(store: store);

      expect(await repository.loadThemeVariant(), AppThemeVariant.dark);
    });

    test('read failure defaults without leaking platform details', () async {
      final SharedPreferencesAppThemeRepository repository =
          SharedPreferencesAppThemeRepository(
        store: _FakeAppThemeStore(
          getFailure: Exception('platform path /home/me leaked'),
        ),
      );

      expect(await repository.loadThemeVariant(), AppThemeVariant.dark);
    });
  });

  group('InMemoryAppThemeRepository', () {
    test('defaults to dark and round-trips a saved variant', () async {
      final InMemoryAppThemeRepository repository =
          InMemoryAppThemeRepository();

      expect(await repository.loadThemeVariant(), AppThemeVariant.dark);

      await repository.saveThemeVariant(AppThemeVariant.light);
      expect(await repository.loadThemeVariant(), AppThemeVariant.light);
    });

    test('honors the seeded initial variant', () async {
      final InMemoryAppThemeRepository repository = InMemoryAppThemeRepository(
        initialVariant: AppThemeVariant.pink,
      );

      expect(await repository.loadThemeVariant(), AppThemeVariant.pink);
    });
  });
}

final class _FakeAppThemeStore implements AppThemeStore {
  _FakeAppThemeStore({
    Map<String, String>? values,
    this.getFailure,
  }) : values = values ?? <String, String>{};

  final Map<String, String> values;
  final Object? getFailure;

  @override
  Future<String?> getString(String key) async {
    final Object? failure = getFailure;
    if (failure != null) {
      throw failure;
    }

    return values[key];
  }

  @override
  Future<void> setString(String key, String value) async {
    values[key] = value;
  }
}
