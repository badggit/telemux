import 'package:shared_preferences/shared_preferences.dart';
import 'package:telemux/models/app_theme_variant.dart';

// A minimal string key/value store, kept local to this module so the theme
// feature stays self-contained and independently removable.
abstract interface class AppThemeStore {
  Future<String?> getString(String key);

  Future<void> setString(String key, String value);
}

abstract interface class AppThemeRepository {
  Future<AppThemeVariant> loadThemeVariant();

  Future<void> saveThemeVariant(AppThemeVariant variant);
}

final class InMemoryAppThemeRepository implements AppThemeRepository {
  InMemoryAppThemeRepository({
    AppThemeVariant? initialVariant,
    this.loadFailure,
    this.saveFailure,
  }) : _variant = initialVariant ?? AppThemeVariant.defaultVariant;

  AppThemeVariant _variant;
  final Object? loadFailure;
  final Object? saveFailure;

  @override
  Future<AppThemeVariant> loadThemeVariant() async {
    final Object? failure = loadFailure;
    if (failure != null) {
      throw failure;
    }

    return _variant;
  }

  @override
  Future<void> saveThemeVariant(AppThemeVariant variant) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _variant = variant;
  }
}

final class SharedPreferencesAppThemeRepository implements AppThemeRepository {
  SharedPreferencesAppThemeRepository({
    AppThemeStore? store,
  }) : _store = store ?? SharedPreferencesAppThemeStore();

  static const String themeVariantKey = 'telemux.app.theme_variant.v1';

  final AppThemeStore _store;

  @override
  Future<AppThemeVariant> loadThemeVariant() async {
    // A read failure must never surface platform details or leave the app
    // themeless, so fall back to the default variant.
    try {
      final String? storedValue = await _store.getString(themeVariantKey);
      return AppThemeVariant.fromStorageValue(storedValue);
    } on Object {
      return AppThemeVariant.defaultVariant;
    }
  }

  @override
  Future<void> saveThemeVariant(AppThemeVariant variant) async {
    await _store.setString(themeVariantKey, variant.storageValue);
  }
}

final class SharedPreferencesAppThemeStore implements AppThemeStore {
  SharedPreferencesAppThemeStore({
    SharedPreferencesAsync? preferences,
  }) : _preferences = preferences ?? SharedPreferencesAsync();

  final SharedPreferencesAsync _preferences;

  @override
  Future<String?> getString(String key) {
    return _preferences.getString(key);
  }

  @override
  Future<void> setString(String key, String value) {
    return _preferences.setString(key, value);
  }
}
