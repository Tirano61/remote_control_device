import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The Balanzas Hook applications this version checks are written in three
/// places: `<queries>` in the manifest, the Kotlin list that is asked about,
/// and the backend's catalog (here, the copy of its document that this version
/// was built against). See docs/applications/APPLICATION_INVENTORY.md.
void main() {
  /// Packages of the catalog that this version leaves out **on purpose**: the
  /// console shows them as `UNKNOWN`. Empty means the whole catalog is checked.
  const leftOutOnPurpose = <String>{};

  List<String> find(String path, RegExp pattern, {String? from, String? to}) {
    var text = File(path).readAsStringSync();
    if (from != null) text = text.substring(text.indexOf(from));
    if (to != null) text = text.substring(0, text.indexOf(to));
    return [for (final match in pattern.allMatches(text)) match.group(1)!];
  }

  final manifest = File(
    'android/app/src/main/AndroidManifest.xml',
  ).readAsStringSync();
  final declared = find(
    'android/app/src/main/AndroidManifest.xml',
    RegExp(r'<package\s+android:name="([^"]+)"'),
  );
  final checked = find(
    'android/app/src/main/kotlin/com/example/remote_control_device/'
        'HookApplicationPackages.kt',
    RegExp(r'^\s*"([\w.]+)",\s*$', multiLine: true),
  );
  final catalog = find(
    'docs/backend/APPLICATION_CATALOG.md',
    RegExp(r'^\| `(\w+(?:\.\w+)+)` \|', multiLine: true),
    from: '## Current entries',
    to: '### Evidence',
  );

  test('the three lists were found', () {
    expect(declared, isNotEmpty);
    expect(checked, isNotEmpty);
    expect(catalog, isNotEmpty);
  });

  test('what is checked is exactly what is declared, once each', () {
    expect(checked, declared);
    expect(checked.toSet(), hasLength(checked.length));
  });

  test('everything checked is in the catalog, or the backend refuses it all',
      () {
    expect(checked.toSet().difference(catalog.toSet()), isEmpty);
  });

  test('the catalog has nothing this version forgets', () {
    expect(catalog.toSet().difference(checked.toSet()), leftOutOnPurpose);
  });

  test('no broad package access, no debug variant, no TeamFlow', () {
    expect(manifest, isNot(contains('permission.QUERY_ALL_PACKAGES')));
    expect(declared.where((id) => id.endsWith('.debug')), isEmpty);
    expect(declared, isNot(contains('com.dramirez.teamflow')));
  });
}
