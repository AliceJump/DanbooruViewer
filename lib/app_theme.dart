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

/// Spacing scale shared by pages so gaps stay on one rhythm.
abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
}

/// Corner radii: controls, media tiles, surfaces (cards, menus), sheets.
abstract final class AppRadius {
  static const double control = 8;
  static const double tile = 10;
  static const double surface = 12;
  static const double sheet = 20;
}

class AppTheme {
  static const _accent = Color(0xFF436B73);

  /// Overlays drawn on top of media ignore the app theme: artwork can be any
  /// color, so controls always sit on a dark scrim with light content.
  static const Color mediaScrim = Color(0x9E000000);
  static const Color onMediaScrim = Colors.white;

  /// Display order for Booru tag category groups.
  static const List<int> tagCategoryOrder = [4, 1, 3, 0, 5];

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  /// The single source for Booru tag category names:
  /// 1 = Artist, 3 = Copyright, 4 = Character, 5/6 = Meta, 0/default = General.
  /// Copyright reads 版权 because 作品 already means a post everywhere else.
  static String categoryDisplayName(int? category) => switch (category) {
    1 => '作者',
    3 => '版权',
    4 => '角色',
    5 || 6 => '元数据',
    0 || null => '通用',
    _ => '分类 $category',
  };

  static TagCategoryPalette categoryPalette(
    BuildContext context,
    int? category,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final displayName = categoryDisplayName(category);
    return switch (category) {
      1 => TagCategoryPalette(
        displayName: displayName,
        foreground: dark ? const Color(0xFFFFB8A8) : const Color(0xFF8A2612),
        background: dark ? const Color(0xFF381812) : const Color(0xFFFCEBE7),
        border: dark ? const Color(0xFF6E3328) : const Color(0xFFE6B5AA),
      ),
      3 => TagCategoryPalette(
        displayName: displayName,
        foreground: dark ? const Color(0xFFE6BDFF) : const Color(0xFF632482),
        background: dark ? const Color(0xFF2D173A) : const Color(0xFFF4EAFB),
        border: dark ? const Color(0xFF5B3373) : const Color(0xFFD4B5E8),
      ),
      4 => TagCategoryPalette(
        displayName: displayName,
        foreground: dark ? const Color(0xFF9CE8B5) : const Color(0xFF166132),
        background: dark ? const Color(0xFF12311E) : const Color(0xFFE6F5EC),
        border: dark ? const Color(0xFF27613D) : const Color(0xFFA9D8BA),
      ),
      5 || 6 => TagCategoryPalette(
        displayName: displayName,
        foreground: dark ? const Color(0xFFC7CFD4) : const Color(0xFF434A4E),
        background: dark ? const Color(0xFF23272A) : const Color(0xFFEFF1F2),
        border: dark ? const Color(0xFF454D52) : const Color(0xFFC5CCD0),
      ),
      _ => TagCategoryPalette(
        displayName: displayName,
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
      borderRadius: BorderRadius.circular(AppRadius.control),
      borderSide: outline,
    );
    final controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.control),
    );
    final surfaceShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.surface),
      side: outline,
    );
    final textTheme = TextTheme(
      headlineSmall: TextStyle(
        fontSize: 22,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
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
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
        color: scheme.onSurfaceVariant,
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
        clipBehavior: Clip.antiAlias,
        shape: surfaceShape,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(shape: controlShape),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: controlShape,
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: controlShape),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(shape: controlShape),
      ),
      listTileTheme: ListTileThemeData(iconColor: scheme.onSurfaceVariant),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.sheet),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        modalBackgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 3,
        shape: surfaceShape,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: controlShape,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        selectedColor: scheme.secondaryContainer,
        shape: controlShape,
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
