import 'package:flutter/material.dart';

/// The application's colours, taken from the Balanzas Hook logo
/// (`assets/logo.png`).
abstract final class AppTheme {
  /// The navy of the logo's oval.
  static const Color navy = Color(0xFF292A61);

  /// The orange of the logo's ring. A decoration only: white or navy text on
  /// it does not reach the contrast small text needs.
  static const Color orange = Color(0xFFE9521D);

  /// The background of every screen: the logo's navy at 10 % over white.
  ///
  /// The logo has a white outline around its orange ring. On white it
  /// disappears, and on the near-white Material derives from the navy it shows
  /// as a faint halo; this light grey is dark enough for it to read as a
  /// border, and light enough for every text on it.
  static const Color background = Color(0xFFEAEAEF);

  static ThemeData light() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: navy,
      primary: navy,
      onPrimary: Colors.white,
      secondary: orange,
      onSecondary: Colors.white,
      surface: background,
    );
    return ThemeData(colorScheme: colorScheme);
  }
}
