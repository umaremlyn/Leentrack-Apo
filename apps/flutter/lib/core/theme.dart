import 'package:flutter/material.dart';

/// The production LeenTrack look (taken from the live web app: tailwind blue-600 primary, the blue → indigo header gradient,
/// green for money in, amber for pending), with soft rounded cards and big touch targets. Light and dark follow the phone's setting.
class AppTheme {
  const AppTheme._();

  static const Color brand = Color(0xFF2563EB); // blue-600: the web app's primary and its PWA theme colour
  static const Color brandDark = Color(0xFF1D4ED8); // blue-700
  static const Color indigo = Color(0xFF4F46E5); // indigo-600
  static const Color success = Color(0xFF16A34A); // green-600: paid, money in
  static const Color warning = Color(0xFFD97706); // amber-600: pending, owed

  /// The header gradient the web dashboard and login hero use.
  static const LinearGradient hero = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [brandDark, brand, indigo]);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness b) {
    final light = b == Brightness.light;
    final scheme = ColorScheme.fromSeed(seedColor: brand, brightness: b).copyWith(
      primary: light ? brand : const Color(0xFF3B82F6),
      onPrimary: Colors.white,
      primaryContainer: light ? const Color(0xFFDBEAFE) : const Color(0xFF1E3A8A),
      onPrimaryContainer: light ? const Color(0xFF1E3A8A) : const Color(0xFFDBEAFE),
      tertiary: warning,
      tertiaryContainer: light ? const Color(0xFFFEF3C7) : const Color(0xFF78350F),
      onTertiaryContainer: light ? const Color(0xFF92400E) : const Color(0xFFFEF3C7),
      error: const Color(0xFFDC2626),
    );
    final tt = ThemeData(useMaterial3: true, colorScheme: scheme).textTheme; // carries the font family; the styles below only add weight
    final isLight = b == Brightness.light;
    final canvas = isLight ? const Color(0xFFF3F4F6) : const Color(0xFF0F172A); // gray-100 / slate-900, as on the web
    final radius = BorderRadius.circular(16);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvas,
      appBarTheme: AppBarTheme(backgroundColor: canvas, surfaceTintColor: Colors.transparent, elevation: 0, scrolledUnderElevation: 0, centerTitle: false, titleTextStyle: tt.titleLarge?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w700)),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: isLight ? Colors.white : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: scheme.outlineVariant.withValues(alpha: isLight ? 0.45 : 0.3))),
      ),
      listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2)),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isLight ? Colors.white : scheme.surfaceContainerHigh,
        border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: scheme.outlineVariant)),
        enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: scheme.outlineVariant)),
        focusedBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: scheme.primary, width: 2)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      ),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(64, 52), shape: RoundedRectangleBorder(borderRadius: radius), textStyle: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(minimumSize: const Size(64, 52), shape: RoundedRectangleBorder(borderRadius: radius), textStyle: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
      floatingActionButtonTheme: FloatingActionButtonThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: isLight ? Colors.white : scheme.surfaceContainer,
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStatePropertyAll(tt.labelMedium?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface)),
      ),
      chipTheme: ChipThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)), side: BorderSide.none),
      dialogTheme: DialogThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24))),
      bottomSheetTheme: const BottomSheetThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24)))),
      snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.5), space: 1),
    );
  }
}

/// Currency symbol for display; unknown currencies show their code.
String currencySymbol(String code) => switch (code.toUpperCase()) {
      'NGN' => '₦',
      'USD' => r'$',
      'GBP' => '£',
      'EUR' => '€',
      'GHS' => 'GH₵',
      'KES' => 'KSh ',
      'ZAR' => 'R',
      _ => '$code ',
    };
