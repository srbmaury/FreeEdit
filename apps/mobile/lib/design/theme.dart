import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Tokens from the FreeEdit design kit (DESIGN_TOKENS.json and UI_UX.md).
@immutable
class FeColors extends ThemeExtension<FeColors> {
  const FeColors({
    required this.background,
    required this.surface,
    required this.raised,
    required this.border,
    required this.text,
    required this.muted,
    required this.primary,
    required this.selected,
    required this.error,
  });

  final Color background, surface, raised, border, text, muted;
  final Color primary, selected, error;

  static const audioTrack = Color(0xFF203B32);
  static const audioWave = Color(0xFF70B89B);
  static const textTrack = Color(0xFF26344D);

  static const dark = FeColors(
    background: Color(0xFF121212),
    surface: Color(0xFF1E1E1E),
    raised: Color(0xFF2C2C2C),
    border: Color(0xFF383838),
    text: Color(0xFFF5F5F5),
    muted: Color(0xFFA3A3A3),
    primary: Color(0xFF2563EB),
    selected: Color(0xFF8AB4F8),
    // The kit's #EF4444 is 4.4:1 on raised surfaces; this passes 4.5:1.
    error: Color(0xFFF87171),
  );

  static const light = FeColors(
    background: Color(0xFFF7F7F7),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFE9E9E9),
    border: Color(0xFFD5D5D5),
    text: Color(0xFF171717),
    muted: Color(0xFF555555),
    primary: Color(0xFF1D4ED8),
    selected: Color(0xFF1D4ED8),
    error: Color(0xFFB91C1C),
  );

  @override
  FeColors copyWith() => this;
  @override
  FeColors lerp(FeColors? other, double t) => t < .5 ? this : (other ?? this);
}

extension ThemeX on BuildContext {
  FeColors get fe => Theme.of(this).extension<FeColors>()!;
  TextTheme get text => Theme.of(this).textTheme;
}

const timecodeStyle = TextStyle(
  fontFamily: 'RobotoMono',
  fontFamilyFallback: ['monospace'],
  fontSize: 12,
);

/// Makes the phone's own bars match the app, whatever theme the phone uses.
SystemUiOverlayStyle systemBars(FeColors c, Brightness brightness) {
  final icons = brightness == Brightness.dark
      ? Brightness.light
      : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarBrightness: brightness,
    statusBarIconBrightness: icons,
    systemNavigationBarColor: c.background,
    systemNavigationBarIconBrightness: icons,
    systemNavigationBarContrastEnforced: false,
  );
}

ThemeData feTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? FeColors.dark : FeColors.light;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.primary,
    onPrimary: Colors.white,
    secondary: c.selected,
    onSecondary: c.background,
    error: c.error,
    onError: c.background,
    surface: c.surface,
    onSurface: c.text,
    onSurfaceVariant: c.muted,
    outline: c.border,
    outlineVariant: c.border,
    surfaceContainerHighest: c.raised,
    surfaceTint: Colors.transparent,
  );
  const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(6)),
  );
  final field = OutlineInputBorder(
    borderRadius: BorderRadius.circular(4),
    borderSide: BorderSide(color: c.border),
  );
  TextStyle style(double size, FontWeight weight, [Color? color]) =>
      TextStyle(fontSize: size, fontWeight: weight, color: color ?? c.text);
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: c.background,
    extensions: [c],
    splashFactory: InkRipple.splashFactory,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    textTheme: TextTheme(
      headlineSmall: style(24, FontWeight.w600),
      titleLarge: style(20, FontWeight.w600),
      titleMedium: style(16, FontWeight.w600),
      titleSmall: style(14, FontWeight.w600),
      bodyLarge: style(16, FontWeight.w400),
      bodyMedium: style(14, FontWeight.w400),
      bodySmall: style(12, FontWeight.w400, c.muted),
      labelLarge: style(14, FontWeight.w600),
      labelMedium: style(12, FontWeight.w500),
      labelSmall: style(12, FontWeight.w500),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.background,
      foregroundColor: c.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      titleTextStyle: style(20, FontWeight.w600),
      shape: Border(bottom: BorderSide(color: c.border)),
    ),
    dividerTheme: DividerThemeData(color: c.border, space: 1, thickness: 1),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: shape,
        backgroundColor: c.primary,
        foregroundColor: Colors.white,
        textStyle: style(14, FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: shape,
        backgroundColor: c.raised,
        foregroundColor: c.text,
        side: BorderSide.none,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: shape,
        foregroundColor: c.selected,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surface,
      border: field,
      enabledBorder: field,
      focusedBorder: field.copyWith(
        borderSide: BorderSide(color: c.selected, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      labelStyle: TextStyle(color: c.muted),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.background,
      indicatorColor: c.raised,
      height: 64,
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected) ? c.selected : c.muted,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontSize: 12,
          color: s.contains(WidgetState.selected) ? c.selected : c.muted,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.raised,
      selectedColor: c.primary,
      disabledColor: c.surface,
      labelStyle: style(14, FontWeight.w500),
      secondaryLabelStyle: style(14, FontWeight.w500, Colors.white),
      side: BorderSide.none,
      showCheckmark: false,
      shape: shape,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: c.primary,
      inactiveTrackColor: c.border,
      thumbColor: c.selected,
      trackHeight: 3,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.primary,
      linearTrackColor: c.raised,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.raised,
      contentTextStyle: TextStyle(color: c.text),
      actionTextColor: c.selected,
      shape: shape,
    ),
    dialogTheme: DialogThemeData(backgroundColor: c.surface, shape: shape),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(color: c.raised, shape: shape),
  );
}
