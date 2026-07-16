import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/app_theme_variant.dart';
import 'package:telemux/providers/app_theme_provider.dart';
import 'package:telemux/theme/app_theme.dart';
import 'package:telemux/widgets/security/authenticated_app_entry.dart';
import 'package:telemux/widgets/security/app_privacy_gate.dart';

class TeleMuxApp extends ConsumerStatefulWidget {
  const TeleMuxApp({this.home, super.key});

  final Widget? home;

  @override
  ConsumerState<TeleMuxApp> createState() => _TeleMuxAppState();
}

final class _TeleMuxAppState extends ConsumerState<TeleMuxApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applyImmersiveMode();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Returning from another activity (e.g. the biometric prompt) can reveal
    // the system bars, so re-apply immersive mode on resume.
    if (state == AppLifecycleState.resumed) {
      _applyImmersiveMode();
    }
  }

  void _applyImmersiveMode() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  Widget build(BuildContext context) {
    // Until the persisted choice loads, render the default variant so there is
    // no flash of a non-default theme on cold start.
    final AppThemeVariant variant =
        ref.watch(appThemeProvider).value ?? AppThemeVariant.defaultVariant;

    return MaterialApp(
      title: 'TeleMux',
      debugShowCheckedModeBanner: false,
      theme: _themeForVariant(variant),
      home: widget.home ?? const AuthenticatedAppEntry(),
      builder: (BuildContext context, Widget? child) {
        return AppPrivacyGate(child: child ?? const SizedBox.shrink());
      },
    );
  }

  ThemeData _themeForVariant(AppThemeVariant variant) {
    return switch (variant) {
      AppThemeVariant.dark => AppTheme.dark,
      AppThemeVariant.light => AppTheme.light,
      AppThemeVariant.pink => AppTheme.pink,
    };
  }
}
