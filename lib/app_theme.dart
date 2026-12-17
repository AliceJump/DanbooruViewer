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
  static const double control = 12;
  static const double tile = 14;
  static const double surface = 20;
  static const double sheet = 28;
}

/// Durations and curves for the app's small, physical-feeling motions.
abstract final class AppMotion {
  static const Duration quick = Duration(milliseconds: 140);
  static const Duration standard = Duration(milliseconds: 260);
  static const Duration expressive = Duration(milliseconds: 420);
  static const Curve enter = Curves.easeOutCubic;
  static const Curve spring = Curves.easeOutBack;
}

class AppTheme {
  static const _seed = Color(0xFF6D5BF6);

  /// The brand: sakura pink through violet to sky cyan.
  static const List<Color> brandColors = [
    Color(0xFFFF6FA3),
    Color(0xFF8B6CFF),
    Color(0xFF3CC8F0),
  ];

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: brandColors,
  );

  /// The warm color of a saved favorite, readable on both themes.
  static const Color favorite = Color(0xFFFF4D8D);

  /// Overlays drawn on top of media ignore the app theme: artwork can be any
  /// color, so controls always sit on a dark scrim with light content.
  static const Color mediaScrim = Color(0x9E000000);
  static const Color onMediaScrim = Colors.white;

  /// Display order for Booru tag category groups.
  static const List<int> tagCategoryOrder = [4, 1, 3, 0, 5];

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  /// A soft tint for a tile that is still loading, stable for a given [seed]
  /// so the gallery reads as a colored mosaic instead of a wall of spinners.
  static Color placeholderTint(BuildContext context, Object seed) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hue = (seed.hashCode % 360).abs().toDouble();
    return HSLColor.fromAHSL(
      1,
      hue,
      dark ? 0.28 : 0.42,
      dark ? 0.17 : 0.90,
    ).toColor();
  }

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
        ColorScheme.fromSeed(seedColor: _seed, brightness: brightness).copyWith(
          primary: dark ? const Color(0xFFB9AEFF) : const Color(0xFF5746E0),
          onPrimary: dark ? const Color(0xFF1B1250) : Colors.white,
          primaryContainer: dark
              ? const Color(0xFF352C7A)
              : const Color(0xFFE6E1FF),
          onPrimaryContainer: dark
              ? const Color(0xFFE6E1FF)
              : const Color(0xFF1F1470),
          secondary: dark ? const Color(0xFFFF9EC4) : const Color(0xFFC2255C),
          onSecondary: dark ? const Color(0xFF4A0F27) : Colors.white,
          secondaryContainer: dark
              ? const Color(0xFF33295E)
              : const Color(0xFFE9E4FF),
          onSecondaryContainer: dark
              ? const Color(0xFFE2DCFF)
              : const Color(0xFF2A1F7A),
          tertiary: dark ? const Color(0xFF7FE3EE) : const Color(0xFF0B7C8A),
          surface: dark ? const Color(0xFF0E0D14) : const Color(0xFFF8F7FC),
          onSurface: dark ? const Color(0xFFECEAF6) : const Color(0xFF17151F),
          onSurfaceVariant: dark
              ? const Color(0xFFA9A5BE)
              : const Color(0xFF5B5870),
          surfaceContainerLowest: dark
              ? const Color(0xFF09080E)
              : const Color(0xFFFFFFFF),
          surfaceContainerLow: dark
              ? const Color(0xFF17161F)
              : const Color(0xFFFFFFFF),
          surfaceContainer: dark
              ? const Color(0xFF1C1B26)
              : const Color(0xFFF2F0F9),
          surfaceContainerHigh: dark
              ? const Color(0xFF22212D)
              : const Color(0xFFEDEAF6),
          surfaceContainerHighest: dark
              ? const Color(0xFF292736)
              : const Color(0xFFE8E5F3),
          outline: dark ? const Color(0xFF6F6B85) : const Color(0xFF83809A),
          outlineVariant: dark
              ? const Color(0xFF2F2D3D)
              : const Color(0xFFDEDAEB),
        );
    final outline = BorderSide(color: scheme.outlineVariant, width: 1);
    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.control),
      borderSide: outline,
    );
    const pill = StadiumBorder();
    final surfaceShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.surface),
      side: outline,
    );
    final textTheme = TextTheme(
      headlineSmall: TextStyle(
        fontSize: 26,
        height: 1.2,
        letterSpacing: -0.4,
        fontWeight: FontWeight.w800,
        color: scheme.onSurface,
      ),
      titleLarge: TextStyle(
        fontSize: 20,
        letterSpacing: -0.2,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleSmall: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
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
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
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
        style: FilledButton.styleFrom(shape: pill),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: pill,
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: pill),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(shape: pill),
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
        elevation: 6,
        shape: surfaceShape,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.tile),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        elevation: 3,
        shape: const CircleBorder(),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainerLow,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        selectedColor: scheme.secondaryContainer,
        shape: pill,
        side: outline,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorColor: scheme.primary,
        dividerColor: scheme.outlineVariant,
        labelStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// The app's mark: a rounded tile filled with the brand gradient.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 34});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: AppTheme.brandGradient,
          borderRadius: BorderRadius.circular(size * 0.3),
          boxShadow: [
            BoxShadow(
              color: AppTheme.brandColors[1].withValues(alpha: 0.35),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Icon(
          Icons.auto_awesome_mosaic_rounded,
          size: size * 0.58,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// Paints [child] (text or an icon) with the brand gradient.
class BrandGradientMask extends StatelessWidget {
  const BrandGradientMask({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => AppTheme.brandGradient.createShader(bounds),
      child: child,
    );
  }
}
