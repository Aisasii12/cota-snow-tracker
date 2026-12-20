import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// Monochrome palette extension supporting ultra-minimalist Dark and Light (Modo Nieve) themes.
@immutable
class CotaPalette extends ThemeExtension<CotaPalette> {
  final Color bg;
  final Color surface;
  final Color surface2;
  final Color surface3;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentInk;
  final bool isDark;

  const CotaPalette({
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.surface3,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentInk,
    required this.isDark,
  });

  static const dark = CotaPalette(
    bg: Color(0xFF09090B),
    surface: Color(0xFF111114),
    surface2: Color(0xFF18181D),
    surface3: Color(0xFF23232A),
    border: Color(0x18FFFFFF),
    borderStrong: Color(0x36FFFFFF),
    textPrimary: Color(0xFFFAFAFA),
    textSecondary: Color(0xFFA1A1AA),
    textMuted: Color(0xFF71717A),
    accent: Color(0xFFFFFFFF),
    accentInk: Color(0xFF09090B),
    isDark: true,
  );

  static const light = CotaPalette(
    bg: Color(0xFFF6F6F8),
    surface: Color(0xFFFFFFFF),
    surface2: Color(0xFFEEEEF2),
    surface3: Color(0xFFE2E2E8),
    border: Color(0x1609090B),
    borderStrong: Color(0x3009090B),
    textPrimary: Color(0xFF09090B),
    textSecondary: Color(0xFF52525B),
    textMuted: Color(0xFF71717A),
    accent: Color(0xFF09090B),
    accentInk: Color(0xFFFFFFFF),
    isDark: false,
  );

  @override
  CotaPalette copyWith({
    Color? bg,
    Color? surface,
    Color? surface2,
    Color? surface3,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentInk,
    bool? isDark,
  }) {
    return CotaPalette(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surface2: surface2 ?? this.surface2,
      surface3: surface3 ?? this.surface3,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentInk: accentInk ?? this.accentInk,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  CotaPalette lerp(ThemeExtension<CotaPalette>? other, double t) {
    if (other is! CotaPalette) return this;
    return CotaPalette(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surface2: Color.lerp(surface2, other.surface2, t)!,
      surface3: Color.lerp(surface3, other.surface3, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentInk: Color.lerp(accentInk, other.accentInk, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

extension CotaThemeContext on BuildContext {
  CotaPalette get cota => Theme.of(this).extension<CotaPalette>() ?? CotaPalette.dark;
}

class AppTheme {
  static ThemeData build(CotaPalette p) {
    final brightness = p.isDark ? Brightness.dark : Brightness.light;
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: p.bg,
      canvasColor: p.bg,
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: p.accent,
        onPrimary: p.accentInk,
        secondary: p.textSecondary,
        onSecondary: p.bg,
        error: p.textPrimary,
        onError: p.bg,
        surface: p.surface,
        onSurface: p.textPrimary,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: p.isDark
            ? SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent)
            : SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent),
      ),
      dividerColor: p.border,
      textTheme: TextTheme(
        headlineMedium: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.5,
          color: p.textPrimary,
        ),
        titleLarge: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.3,
          color: p.textPrimary,
        ),
        titleMedium: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          color: p.textPrimary,
        ),
        bodyMedium: TextStyle(
          fontSize: 13.5,
          color: p.textPrimary,
          height: 1.4,
        ),
        bodySmall: TextStyle(
          fontSize: 12,
          color: p.textSecondary,
          height: 1.35,
        ),
        labelSmall: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.1,
          color: p.textMuted,
        ),
      ),
      extensions: [p],
    );
  }
}

TextStyle monoStyle(
  BuildContext context, {
  double size = 12,
  FontWeight weight = FontWeight.w500,
  Color? color,
  double? letterSpacing,
}) {
  return TextStyle(
    fontFamily: 'monospace',
    fontSize: size,
    fontWeight: weight,
    color: color ?? context.cota.textPrimary,
    letterSpacing: letterSpacing,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}
