import 'package:flutter/material.dart';

/// The Balanzas Hook logo.
///
/// The picture is always shown whole and with its own proportions: it is
/// fitted inside a square with [BoxFit.contain], so a replacement of another
/// shape would be letterboxed, never stretched or cut. The square is sized
/// from the shortest side of the screen, which a rotation does not change, so
/// the logo keeps its size between portrait and landscape.
///
/// Pages place it through [BrandLogoLayout].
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

    return Image.asset(
      assetName,
      width: dimension,
      height: dimension,
      fit: BoxFit.contain,
      // Decoded at the size it is drawn at rather than at the file's own,
      // which is several times larger. Only the width is given, so the
      // decoder keeps the proportions.
      cacheWidth: (dimension * pixelRatio).round(),
      semanticLabel: semanticLabel,
    );
  }
}

/// A page's [child] with the [BrandLogo]: above it on a screen taller than
/// wide, beside it on one wider than tall.
///
/// Beside, because in landscape height is what a page is short of and width
/// is spare. On a T10A turned sideways a live assistance already takes most of
/// the height, and a logo on top would push FINALIZAR below the edge of the
/// screen; beside it, the content keeps the height it had without the logo.
class BrandLogoLayout extends StatelessWidget {
  const BrandLogoLayout({required this.child, this.belowLogo, super.key});

  /// The page's own content, constrained to its own width.
  final Widget child;

  /// Goes under the logo when the logo is beside [child], where it costs
  /// [child] no height. Not shown otherwise: the page puts it in [child].
  final Widget? belowLogo;

  /// Whether the logo is beside the content rather than above it.
  static bool isBeside(BuildContext context) =>
      MediaQuery.orientationOf(context) == Orientation.landscape;

  static const double _besideMaxWidth = 200;
  static const double _gapBelow = 8;
  static const double _gapBeside = 48;

  @override
  Widget build(BuildContext context) {
    if (isBeside(context)) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (belowLogo case final belowLogo?)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _besideMaxWidth),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrandLogo(),
                  const SizedBox(height: _gapBelow),
                  belowLogo,
                ],
              ),
            )
          else
            const BrandLogo(),
          const SizedBox(width: _gapBeside),
          Flexible(child: child),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const BrandLogo(),
        const SizedBox(height: _gapBelow),
        child,
      ],
    );
  }
}

/// The ASISTENCIA REMOTA heading of the screens that carry the logo: in the
/// logo's navy, over a short bar of the orange of its ring.
///
/// The orange is a stroke and not a text colour: text in it, or on it, would
/// not reach the contrast small text needs.
class BrandTitle extends StatelessWidget {
  const BrandTitle({super.key});

  static const String text = 'ASISTENCIA REMOTA';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(
            letterSpacing: 2,
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: Container(
            width: 40,
            height: 3,
            decoration: BoxDecoration(
              color: theme.colorScheme.secondary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ],
    );
  }
}
