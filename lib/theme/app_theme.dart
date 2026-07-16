import 'package:flutter/material.dart';

class AppTheme {
  const AppTheme._();

  // The brand teal seed shared by the dark and light variants.
  static const Color _brandSeed = Color(0xFF175C4A);
  // A vivid pink seed for the optional pink variant.
  static const Color _pinkSeed = Color(0xFFD81B60);

  static ThemeData get dark => _fromSeed(_brandSeed, Brightness.dark);

  static ThemeData get light => _fromSeed(_brandSeed, Brightness.light);

  static ThemeData get pink => _fromSeed(_pinkSeed, Brightness.light);

  static ThemeData _fromSeed(Color seedColor, Brightness brightness) {
    final ColorScheme colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );

    return ThemeData(
      colorScheme: colorScheme,
      useMaterial3: true,
      scaffoldBackgroundColor: colorScheme.surface,
      appBarTheme: const AppBarTheme(centerTitle: false),
    );
  }
}
