import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/app_theme.dart';
import 'package:remote_control_device/features/device/presentation/widgets/brand_logo.dart';

/// The theme is the logo's: if the corporate logo changes, this is what says
/// the colours have to be looked at again.
void main() {
  test('the screens are white, with the navy and the orange of the logo', () {
    final theme = AppTheme.light();

    expect(theme.colorScheme.primary, AppTheme.navy);
    expect(theme.colorScheme.onPrimary, Colors.white);
    expect(theme.colorScheme.secondary, AppTheme.orange);
    expect(theme.colorScheme.surface, Colors.white);
    expect(theme.scaffoldBackgroundColor, Colors.white);
  });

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
    // white, the outline that a white background makes disappear.
    final row = height ~/ 2;
    final firstOpaque = List.generate(
      width,
      (x) => (row * width + x) * 4,
    ).firstWhere((offset) => rgba.getUint8(offset + 3) == 255);
    expect(near(firstOpaque, AppTheme.background), isTrue);
  });
}
