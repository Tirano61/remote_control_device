import 'package:flutter/material.dart';

/// The application's colours, taken from the Balanzas Hook logo
/// (`assets/logo.png`).
abstract final class AppTheme {
  /// The navy of the logo's oval.
  static const Color navy = Color(0xFF292A61);

  /// The orange of the logo's ring. A decoration only: white or navy text on
  /// it does not reach the contrast small text needs.
  static const Color orange = Color(0xFFE9521D);

  /// The logo's own white: the background of every screen.
  ///
  /// The logo has a white outline around its orange ring. On a white screen
  /// that outline is part of the background, which is why it is white and not
  /// the tinted near-white Material would derive from the navy.
  static const Color background = Colors.white;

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
