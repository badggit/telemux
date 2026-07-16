// The app-wide color theme the user picked. Persisted as a non-secret setting;
// `dark` is the default so fresh installs open in the dark theme.
enum AppThemeVariant {
  dark('dark'),
  light('light'),
  pink('pink');

  const AppThemeVariant(this.storageValue);

  final String storageValue;

  static const AppThemeVariant defaultVariant = AppThemeVariant.dark;

  static AppThemeVariant fromStorageValue(String? value) {
    for (final AppThemeVariant variant in AppThemeVariant.values) {
      if (variant.storageValue == value) {
        return variant;
      }
    }

    return defaultVariant;
  }
}

extension AppThemeVariantLabel on AppThemeVariant {
  String get label {
    return switch (this) {
      AppThemeVariant.dark => 'Dark',
      AppThemeVariant.light => 'Light',
      AppThemeVariant.pink => 'Pink',
    };
  }
}
