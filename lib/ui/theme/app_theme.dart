import 'package:flutter/material.dart';

/// Soft, bright studio UI inspired by modern mobile recording apps.
class SoftColors {
  const SoftColors._();

  static const Color bg = Color(0xFFF7F8FA);
  static const Color card = Color(0xFFFFFFFF);
  static const Color cardAlt = Color(0xFFF2F5F7);
  static const Color mint = Color(0xFF35C7A7);
  static const Color mintSoft = Color(0xFFE5F8F3);
  static const Color coral = Color(0xFFFF4F7A);
  static const Color purple = Color(0xFF8E66FF);
  static const Color purpleSoft = Color(0xFFF0E9FF);
  static const Color blue = Color(0xFF4A8CFF);
  static const Color blueSoft = Color(0xFFE9F1FF);
  static const Color text = Color(0xFF151821);
  static const Color textMuted = Color(0xFF7E8490);
  static const Color line = Color(0xFFE7EAF0);
  static const Color shadow = Color(0x1F72808F);
  static const Color danger = Color(0xFFFF4F6A);
}

class AppTheme {
  const AppTheme._();

  static ThemeData dark() => light();

  static ThemeData light() {
    final base = ThemeData.light(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: SoftColors.bg,
      colorScheme: base.colorScheme.copyWith(
        brightness: Brightness.light,
        primary: SoftColors.mint,
        secondary: SoftColors.purple,
        surface: SoftColors.card,
        error: SoftColors.danger,
      ),
      textTheme: base.textTheme.apply(
        bodyColor: SoftColors.text,
        displayColor: SoftColors.text,
      ),
      iconTheme: const IconThemeData(color: SoftColors.text),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: SoftColors.text,
        elevation: 0,
        centerTitle: false,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: SoftColors.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: SoftColors.card,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: const BorderSide(color: SoftColors.mint, width: 1.4),
        ),
        hintStyle: const TextStyle(color: SoftColors.textMuted),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: SoftColors.text,
        contentTextStyle: const TextStyle(color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }
}
