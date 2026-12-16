import 'package:flutter/material.dart';

/// Semantic colors and metadata for a Booru tag category (WCAG AA+ >= 4.5:1
/// contrast verified across both Light and Dark themes).
class TagCategoryPalette {
  final Color foreground;
  final Color background;
  final Color border;
  final String displayName;

  const TagCategoryPalette({
    required this.foreground,
    required this.background,
    required this.border,
    required this.displayName,
  });
}

class AppTheme {
  static const _accent = Color(0xFF436B73);

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  /// Resolves the Booru 5-category semantic palette:
  /// 1 = Artist (作者), 3 = Copyright (作品/版权), 4 = Character (角色),
  /// 5/6 = Meta (元数据), 0/default = General (普通/通用).
  static TagCategoryPalette categoryPalette(
    BuildContext context,
    int? category,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return switch (category) {
      1 => TagCategoryPalette(
        displayName: '作者',
        foreground: dark ? const Color(0xFFFFB8A8) : const Color(0xFF8A2612),
        background: dark ? const Color(0xFF381812) : const Color(0xFFFCEBE7),
        border: dark ? const Color(0xFF6E3328) : const Color(0xFFE6B5AA),
      ),
      3 => TagCategoryPalette(
        displayName: '版权',
        foreground: dark ? const Color(0xFFE6BDFF) : const Color(0xFF632482),
        background: dark ? const Color(0xFF2D173A) : const Color(0xFFF4EAFB),
        border: dark ? const Color(0xFF5B3373) : const Color(0xFFD4B5E8),
      ),
      4 => TagCategoryPalette(
        displayName: '角色',
        foreground: dark ? const Color(0xFF9CE8B5) : const Color(0xFF166132),
        background: dark ? const Color(0xFF12311E) : const Color(0xFFE6F5EC),
        border: dark ? const Color(0xFF27613D) : const Color(0xFFA9D8BA),
      ),
      5 || 6 => TagCategoryPalette(
        displayName: '元数据',
        foreground: dark ? const Color(0xFFC7CFD4) : const Color(0xFF434A4E),
        background: dark ? const Color(0xFF23272A) : const Color(0xFFEFF1F2),
        border: dark ? const Color(0xFF454D52) : const Color(0xFFC5CCD0),
      ),
      _ => TagCategoryPalette(
        displayName: '通用',
        foreground: dark ? const Color(0xFFB4E0E4) : const Color(0xFF1F5159),
        background: dark ? const Color(0xFF192A2D) : const Color(0xFFEAF3F4),
        border: dark ? const Color(0xFF335359) : const Color(0xFFB3CFD3),
      ),
    };
  }

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: _accent,
          brightness: brightness,
        ).copyWith(
          primary: dark ? const Color(0xFFAAD1D5) : _accent,
          surface: dark ? const Color(0xFF15181A) : const Color(0xFFFAFAF9),
          surfaceContainerLow: dark
              ? const Color(0xFF202427)
              : const Color(0xFFFFFFFF),
          surfaceContainerHighest: dark
              ? const Color(0xFF292E32)
              : const Color(0xFFF0F2F1),
          outlineVariant: dark
              ? const Color(0xFF3D4548)
              : const Color(0xFFD9DDDC),
        );
    final outline = BorderSide(color: scheme.outlineVariant, width: 0.5);
    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: outline,
    );
    final textTheme = TextTheme(
      titleLarge: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      titleSmall: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      bodyLarge: TextStyle(
        fontSize: 16,
        height: 1.5,
        fontWeight: FontWeight.w400,
        color: scheme.onSurface,
      ),
      bodyMedium: TextStyle(
        fontSize: 14,
        height: 1.5,
        fontWeight: FontWeight.w400,
        color: scheme.onSurface,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: scheme.onSurfaceVariant,
      ),
      labelLarge: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      labelSmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: scheme.onSurfaceVariant,
      ),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: outline,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: scheme.primary),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        selectedColor: scheme.surfaceContainerHighest,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        side: outline,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 0.5,
        space: 1,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: scheme.onSurface,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorColor: scheme.primary,
        dividerColor: scheme.outlineVariant,
        labelStyle: const TextStyle(fontWeight: FontWeight.w500),
      ),
    );
  }
}
