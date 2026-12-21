import 'package:flutter/widgets.dart';

/// The Balanzas Hook logo, on top of the activation form and of the main
/// screen.
///
/// The picture is always shown whole and with its own proportions: it is
/// fitted inside a square with [BoxFit.contain], so a replacement of another
/// shape would be letterboxed, never stretched or cut. The square is sized
/// from the shortest side of the screen, which a rotation does not change, so
/// the logo keeps its size between portrait and landscape.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key});

  /// The corporate file itself, declared in `pubspec.yaml`: no copy and no
  /// resized variant of it is kept. Its transparent margin is part of the
  /// picture and works as the space around it.
  static const String assetName = 'assets/logo.png';

  /// What a screen reader says for it.
  static const String semanticLabel = 'Balanzas Hook';

  /// A fifth of the shortest side: 155 dp on a 10-inch tablet such as the
  /// T10A (774 dp). Never under [minDimension], so it is still recognisable
  /// on a phone, nor over [maxDimension], so it never crowds out the form.
  static const double _shortestSideFraction = 0.2;
  static const double minDimension = 96;
  static const double maxDimension = 160;

  /// The side of the square the logo is fitted into, on a screen of [screen]
  /// logical pixels.
  static double dimensionFor(Size screen) =>
      (screen.shortestSide * _shortestSideFraction).clamp(
        minDimension,
        maxDimension,
      );

  @override
  Widget build(BuildContext context) {
    final dimension = dimensionFor(MediaQuery.sizeOf(context));
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);

    // Centred: a stretching Column would otherwise widen the square.
    return Center(
      child: Image.asset(
        assetName,
        width: dimension,
        height: dimension,
        fit: BoxFit.contain,
        // Decoded at the size it is drawn at rather than at the file's own,
        // which is several times larger. Only the width is given, so the
        // decoder keeps the proportions.
        cacheWidth: (dimension * pixelRatio).round(),
        semanticLabel: semanticLabel,
      ),
    );
  }
}
