import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/app_theme.dart';
import 'package:remote_control_device/features/device/presentation/widgets/brand_logo.dart';

/// The theme is the logo's: if the corporate logo changes, this is what says
/// the colours have to be looked at again.
void main() {
  test('the screens are in the navy and the orange of the logo', () {
    final theme = AppTheme.light();

    expect(theme.colorScheme.primary, AppTheme.navy);
    expect(theme.colorScheme.onPrimary, Colors.white);
    expect(theme.colorScheme.secondary, AppTheme.orange);
    expect(theme.colorScheme.surface, AppTheme.background);
    expect(theme.scaffoldBackgroundColor, AppTheme.background);
  });

  test(
    'the background is light, yet the logo\'s white outline shows on it',
    () {
      double contrast(Color a, Color b) {
        final (light, dark) = (a.computeLuminance(), b.computeLuminance());
        return (light > dark)
            ? (light + 0.05) / (dark + 0.05)
            : (dark + 0.05) / (light + 0.05);
      }

      // The logo's navy at 10 % over white.
      final tint = Color.alphaBlend(
        AppTheme.navy.withValues(alpha: 0.10),
        Colors.white,
      );
      expect(AppTheme.background.r, moreOrLessEquals(tint.r, epsilon: 1 / 255));
      expect(AppTheme.background.g, moreOrLessEquals(tint.g, epsilon: 1 / 255));
      expect(AppTheme.background.b, moreOrLessEquals(tint.b, epsilon: 1 / 255));

      // The near-white Material derived before gave 1.05, and the outline was a
      // faint halo; pure white gives 1, and it was gone.
      expect(contrast(Colors.white, AppTheme.background), greaterThan(1.15));
      // Navy text on it keeps far more than the 7:1 of WCAG AAA.
      expect(contrast(AppTheme.navy, AppTheme.background), greaterThan(7));
    },
  );

  testWidgets('navy and orange are the logo\'s, and its outline is white', (
    tester,
  ) async {
    final (width, height, rgba) = (await tester.runAsync(() async {
      final data = await rootBundle.load(BrandLogo.assetName);
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
      final image = (await codec.getNextFrame()).image;
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (image.width, image.height, pixels!);
    }))!;

    bool near(int offset, Color color) {
      int channel(double value) => (value * 255).round();
      return (rgba.getUint8(offset) - channel(color.r)).abs() <= 3 &&
          (rgba.getUint8(offset + 1) - channel(color.g)).abs() <= 3 &&
          (rgba.getUint8(offset + 2) - channel(color.b)).abs() <= 3;
    }

    var opaque = 0, navy = 0, orange = 0;
    for (var offset = 0; offset < rgba.lengthInBytes; offset += 4) {
      if (rgba.getUint8(offset + 3) != 255) continue;
      opaque++;
      if (near(offset, AppTheme.navy)) navy++;
      if (near(offset, AppTheme.orange)) orange++;
    }
    // The oval and the ring, not a stray pixel of either colour.
    expect(navy / opaque, greaterThan(0.3));
    expect(orange / opaque, greaterThan(0.05));

    // From the left edge, along the middle row: the first opaque pixel is
    // white, the outline the background has to let show.
    final row = height ~/ 2;
    final firstOpaque = List.generate(
      width,
      (x) => (row * width + x) * 4,
    ).firstWhere((offset) => rgba.getUint8(offset + 3) == 255);
    expect(near(firstOpaque, Colors.white), isTrue);
  });
}
