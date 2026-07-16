import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/app_theme_variant.dart';
import 'package:telemux/services/settings/app_theme_repository.dart';

final Provider<AppThemeRepository> appThemeRepositoryProvider =
    Provider<AppThemeRepository>((Ref ref) {
  return SharedPreferencesAppThemeRepository();
});

final AsyncNotifierProvider<AppThemeController, AppThemeVariant>
    appThemeProvider =
    AsyncNotifierProvider<AppThemeController, AppThemeVariant>(
  AppThemeController.new,
);

final class AppThemeController extends AsyncNotifier<AppThemeVariant> {
  @override
  Future<AppThemeVariant> build() {
    return ref.watch(appThemeRepositoryProvider).loadThemeVariant();
  }

  Future<void> saveVariant(AppThemeVariant variant) async {
    final AppThemeRepository repository = ref.read(appThemeRepositoryProvider);
    await repository.saveThemeVariant(variant);
    state = AsyncData<AppThemeVariant>(variant);
  }
}
