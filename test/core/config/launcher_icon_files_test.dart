import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// The launcher icon, as `dart run flutter_launcher_icons` leaves it.
///
/// The generated resources are versioned, so nothing regenerates them during a
/// build: a change to the configuration in `pubspec.yaml` without running the
/// generator again, or a flavor that brings an icon of its own, has to fail
/// here rather than ship the wrong icon.
void main() {
  const res = 'android/app/src/main/res';
  const densities = {
    'mdpi': 1.0,
    'hdpi': 1.5,
    'xhdpi': 2.0,
    'xxhdpi': 3.0,
    'xxxhdpi': 4.0,
  };

  final pubspec = File('pubspec.yaml').readAsStringSync();

  /// A value of the `flutter_launcher_icons` section of pubspec.yaml.
  String setting(String key) {
    final section = pubspec.substring(
      pubspec.indexOf(RegExp(r'^flutter_launcher_icons:', multiLine: true)),
    );
    final match = RegExp(
      '^  $key: "?([^"\\r\\n]*)"?\\r?\$',
      multiLine: true,
    ).firstMatch(section);
    if (match == null) fail('pubspec.yaml: flutter_launcher_icons.$key');
    return match.group(1)!;
  }

  /// Width and height of a PNG, from its header.
  (int, int) pngSize(String path) {
    final header = ByteData.sublistView(File(path).readAsBytesSync(), 0, 24);
    return (header.getUint32(16), header.getUint32(20));
  }

  test('the icon is made from the corporate artwork, which is versioned', () {
    expect(setting('image_path'), 'assets/icon/icon.png');
    expect(setting('adaptive_icon_foreground'), 'assets/icon/icon.png');
    expect(File('assets/icon/icon.png').existsSync(), isTrue);
    expect(setting('android'), 'true');
  });

  test('every density has the icon and the adaptive foreground', () {
    for (final MapEntry(key: density, value: scale) in densities.entries) {
      final legacy = (48 * scale).round();
      final foreground = (108 * scale).round();
      expect(pngSize('$res/mipmap-$density/ic_launcher.png'), (
        legacy,
        legacy,
      ), reason: density);
      expect(
        pngSize('$res/drawable-$density/ic_launcher_foreground.png'),
        (foreground, foreground),
        reason: density,
      );
    }
  });

  test('the adaptive icon has the background and inset configured', () {
    final adaptive = File(
      '$res/mipmap-anydpi-v26/ic_launcher.xml',
    ).readAsStringSync();
    expect(
      adaptive,
      contains('android:drawable="@color/ic_launcher_background"'),
    );
    expect(
      adaptive,
      contains('android:drawable="@drawable/ic_launcher_foreground"'),
    );
    expect(
      adaptive,
      contains('android:inset="${setting('adaptive_icon_foreground_inset')}%"'),
    );
    expect(
      File('$res/values/colors.xml').readAsStringSync(),
      contains(
        '<color name="ic_launcher_background">'
        '${setting('adaptive_icon_background')}</color>',
      ),
    );
  });

  test('every flavor uses the one icon of main', () {
    expect(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      contains('android:icon="@mipmap/ic_launcher"'),
    );
    for (final flavor in ['development', 'lab', 'production']) {
      final directory = Directory('android/app/src/$flavor');
      final icons = directory
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.uri.pathSegments.last)
          .where((name) => name.startsWith('ic_launcher'));
      expect(icons, isEmpty, reason: '$flavor brings its own launcher icon');
    }
  });
}
