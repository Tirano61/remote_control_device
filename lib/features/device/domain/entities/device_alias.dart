/// The backend's rules for the alias (`docs/backend/ENDPOINTS.md`, "Alias
/// rules"), checked before sending so the user finds out while typing. The
/// backend decides: its `400` is handled all the same.
abstract final class DeviceAliasRules {
  /// In Unicode code points, once trimmed — not in UTF-16 units, which is what
  /// `String.length` counts.
  static const int maxLength = 60;

  static final RegExp _printableLine = RegExp(
    r'^[^\p{C}\p{Zl}\p{Zp}]*$',
    unicode: true,
  );

  /// What the backend stores for [text]: trimmed, and `null` when nothing is
  /// left.
  static String? normalize(String? text) {
    final trimmed = text?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  static int lengthOf(String text) => text.trim().runes.length;

  static DeviceAliasProblem? check(String text) {
    if (!_printableLine.hasMatch(text.trim())) {
      return DeviceAliasProblem.unsupportedCharacter;
    }
    if (lengthOf(text) > maxLength) return DeviceAliasProblem.tooLong;
    return null;
  }
}

enum DeviceAliasProblem {
  tooLong,

  /// A control or format character. Emojis joined out of several carry one.
  unsupportedCharacter,
}
