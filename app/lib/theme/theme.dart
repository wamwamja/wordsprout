import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

class SproutColors {
  static const background = Color(0xFFFFF8EC);
  static const surface = Color(0xFFFFFDF8);
  static const ink = Color(0xFF2F3A33);
  // Darkened from #6C7A70 to reach 4.5:1 on the paper background (7.4).
  static const inkSoft = Color(0xFF5A6659);
  static const leaf = Color(0xFF5FAF7A);
  // Button fill: same hue as `leaf`, dark enough for white 16px text (5.1:1).
  static const leafButton = Color(0xFF3D7A52);
  static const leafDark = Color(0xFF3E8A5C);
  static const leafWash = Color(0xFFE8F3EA);
  // Product design 12.5: the garden browser below the profile-tinted header
  // uses an opaque warm-grey canvas; cards keep the rice-white surface.
  static const gardenCanvas = Color(0xFFF7F5EE);
  static const gardenSelectedInk = Color(0xFF27583A);
  static const gardenDisabledFill = Color(0xFFEFEBE2);
  static const gardenDisabledInk = Color(0xFF8A8478);
  static const sun = Color(0xFFF2C14E);
  static const coral = Color(0xFFEF8354);
  static const sky = Color(0xFF7FB7D9);
  static const border = Color(0xFFE8DFD0);
  static const borderStrong = Color(0xFFD8CBB6);
  static const danger = Color(0xFFC75C4A);
}

// One wash/accent pair per preset avatar, so "avatar + colour" is a single
// 12-way choice (product design 6.1 / 6.7).
const profilePalette = <List<Color>>[
  [Color(0xFFDDF0E1), Color(0xFF5FAF7A)],
  [Color(0xFFFFEBC9), Color(0xFFE0A83B)],
  [Color(0xFFFFDFD3), Color(0xFFEF8354)],
  [Color(0xFFDCEBF7), Color(0xFF7FB7D9)],
  [Color(0xFFF0E4F7), Color(0xFF9A7BB8)],
  [Color(0xFFF7E4EC), Color(0xFFD47A9A)],
  [Color(0xFFE3F1EE), Color(0xFF4E9C8E)],
  [Color(0xFFF1EEDC), Color(0xFF8C8A4A)],
  [Color(0xFFFBE8DC), Color(0xFFCB7A3E)],
  [Color(0xFFE7E9F6), Color(0xFF6C74B8)],
  [Color(0xFFF3E9DB), Color(0xFFA98456)],
  [Color(0xFFE9E9E3), Color(0xFF7E8578)],
];

const avatarChoices = <String>[
  '🌱',
  '🌿',
  '🌼',
  '🐧',
  '🦊',
  '🐳',
  '🍎',
  '🚀',
  '🌈',
  '🐱',
  '🐰',
  '⭐',
];

const _windowsFontFamily = 'Microsoft YaHei UI';
const _windowsFontFallback = [
  'Microsoft YaHei',
  'Microsoft JhengHei UI',
  'Segoe UI',
  'Segoe UI Emoji',
  'SimSun-ExtB',
];

/// Material replaces the default text style when a control supplies its own.
TextStyle sproutControlTextStyle(TextStyle style) {
  if (defaultTargetPlatform != TargetPlatform.windows) return style;
  return style.copyWith(
    fontFamily: _windowsFontFamily,
    fontFamilyFallback: _windowsFontFallback,
  );
}

Widget sproutTextSelectionMenu(
  BuildContext context,
  EditableTextState editable,
) {
  if (Theme.of(context).platform != TargetPlatform.windows) {
    return SystemContextMenu.isSupportedByField(editable)
        ? SystemContextMenu.editableText(editableTextState: editable)
        : AdaptiveTextSelectionToolbar.editableText(editableTextState: editable);
  }
  final style = sproutControlTextStyle(
    const TextStyle(fontSize: 14, letterSpacing: -0.15),
  );
  return AdaptiveTextSelectionToolbar(
    anchors: editable.contextMenuAnchors,
    children: [
      for (final item in editable.contextMenuButtonItems)
        DesktopTextSelectionToolbarButton(
          onPressed: item.onPressed,
          child: Text(
            AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
    ],
  );
}

ThemeData buildSproutTheme() {
  final isWindows = defaultTargetPlatform == TargetPlatform.windows;
  final base = ThemeData(
    useMaterial3: true,
    fontFamily: isWindows ? _windowsFontFamily : null,
    fontFamilyFallback: isWindows ? _windowsFontFallback : null,
    colorScheme: ColorScheme.fromSeed(
      seedColor: SproutColors.leaf,
      brightness: Brightness.light,
      surface: SproutColors.surface,
    ).copyWith(
      primary: SproutColors.leaf,
      onPrimary: Colors.white,
      secondary: SproutColors.sun,
      tertiary: SproutColors.coral,
      error: SproutColors.danger,
      surface: SproutColors.surface,
      onSurface: SproutColors.ink,
    ),
    scaffoldBackgroundColor: SproutColors.background,
  );

  final textTheme = base.textTheme.copyWith(
    displaySmall: base.textTheme.displaySmall?.copyWith(
      fontSize: 32,
      fontWeight: FontWeight.w700,
      color: SproutColors.ink,
      letterSpacing: -0.5,
    ),
    headlineMedium: base.textTheme.headlineMedium?.copyWith(
      fontSize: 26,
      fontWeight: FontWeight.w700,
      color: SproutColors.ink,
      letterSpacing: -0.3,
    ),
    headlineSmall: base.textTheme.headlineSmall?.copyWith(
      fontSize: 21,
      fontWeight: FontWeight.w600,
      color: SproutColors.ink,
    ),
    titleLarge: base.textTheme.titleLarge?.copyWith(
      fontSize: 18,
      fontWeight: FontWeight.w600,
      color: SproutColors.ink,
    ),
    titleMedium: base.textTheme.titleMedium?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      color: SproutColors.ink,
    ),
    bodyLarge: base.textTheme.bodyLarge?.copyWith(
      fontSize: 16,
      height: 1.5,
      color: SproutColors.ink,
    ),
    bodyMedium: base.textTheme.bodyMedium?.copyWith(
      fontSize: 14,
      height: 1.5,
      color: SproutColors.inkSoft,
    ),
    labelLarge: base.textTheme.labelLarge?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w600,
    ),
  );

  return base.copyWith(
    textTheme: textTheme,
    appBarTheme: const AppBarTheme(
      backgroundColor: SproutColors.background,
      surfaceTintColor: Colors.transparent,
      foregroundColor: SproutColors.ink,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: SproutColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: const BorderSide(color: SproutColors.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.7),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: SproutColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: SproutColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: SproutColors.leaf, width: 2),
      ),
      labelStyle: const TextStyle(color: SproutColors.inkSoft),
      hintStyle: const TextStyle(color: SproutColors.inkSoft),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: SproutColors.leafButton,
        foregroundColor: Colors.white,
        minimumSize: const Size(48, 52),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        textStyle: sproutControlTextStyle(
          const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: SproutColors.ink,
        minimumSize: const Size(48, 52),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        side: const BorderSide(color: SproutColors.borderStrong),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: SproutColors.leafDark,
        minimumSize: const Size(48, 44),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: Colors.white.withValues(alpha: 0.6),
      selectedColor: SproutColors.leafWash,
      side: const BorderSide(color: SproutColors.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: sproutControlTextStyle(
        const TextStyle(color: SproutColors.ink),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    ),
    dividerTheme: const DividerThemeData(
      color: SproutColors.border,
      thickness: 1,
      space: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: SproutColors.ink,
      contentTextStyle: sproutControlTextStyle(
        const TextStyle(color: Colors.white, fontSize: 14),
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: SproutColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: textTheme.headlineSmall,
      contentTextStyle: textTheme.bodyLarge,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: SproutColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: SproutColors.inkSoft,
      textColor: SproutColors.ink,
    ),
  );
}

/// The colour follows the chosen avatar, so the 12 presets are 12 stable
/// avatar/colour combinations.
List<Color> profileColorsForAvatar(String avatar) {
  final index = avatarChoices.indexOf(avatar);
  return profilePalette[(index < 0 ? 0 : index) % profilePalette.length];
}

/// Opaque profile wash for the garden header (product design 12.5). Blending
/// it with the warm canvas keeps the header independent of the macOS system
/// appearance, so a translucent surface cannot show through as a dark strip.
Color gardenHeaderColor(String avatar) {
  final wash = profileColorsForAvatar(avatar)[0];
  return Color.alphaBlend(
    wash.withValues(alpha: 0.45),
    SproutColors.gardenCanvas,
  );
}

List<Color> profileColors(String profileId) {
  var hash = 0;
  for (final code in profileId.codeUnits) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return profilePalette[hash % profilePalette.length];
}
