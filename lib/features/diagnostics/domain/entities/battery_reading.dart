import 'package:equatable/equatable.dart';

/// The charging state Android reports in `BatteryManager.EXTRA_STATUS`, one
/// value per `BATTERY_STATUS_*` constant.
///
/// Kept apart from [isCharging] on purpose: Android distinguishes five
/// situations and the backend has one boolean. Which of them count as
/// "charging" is decided here, once.
enum BatteryChargeStatus {
  /// `BATTERY_STATUS_CHARGING`: power connected and the battery taking charge.
  charging,

  /// `BATTERY_STATUS_DISCHARGING`: running on battery.
  discharging,

  /// `BATTERY_STATUS_NOT_CHARGING`: power connected, but the battery is not
  /// taking charge (too hot, charge limit reached, a weak charger, or what
  /// some devices report while unplugged).
  notCharging,

  /// `BATTERY_STATUS_FULL`: power connected and the charge complete.
  full,

  /// `BATTERY_STATUS_UNKNOWN`, a value Android does not document, or no status
  /// at all.
  unknown;

  /// What `isCharging` is published as: `true` only when Android says
  /// `CHARGING`.
  ///
  /// A tablet on its charger with a full battery is **not** charging
  /// ([full] → `false`), and neither is one plugged in that does not take
  /// charge ([notCharging] → `false`). [unknown] is `null`: nothing is
  /// published rather than a guess.
  bool? get isCharging => switch (this) {
    charging => true,
    discharging || notCharging || full => false,
    unknown => null,
  };
}

/// What Android said about the battery the last time it said something.
///
/// Either half can be unknown. An unknown value stays `null` all the way to
/// the wire, where it is left out of the publication: the contract keeps the
/// previous value of a field that is not sent, and `0` is a real reading, not
/// a stand-in for "unknown".
final class BatteryReading extends Equatable {
  const BatteryReading({this.level, this.status = BatteryChargeStatus.unknown})
    : assert(
        level == null || (level >= 0 && level <= 100),
        'a battery level is a percentage',
      );

  /// Nothing known: no battery, no event yet, or an event that could not be
  /// read.
  static const BatteryReading unknown = BatteryReading();

  /// Percentage, `0`–`100`, or `null` when Android did not give a usable one.
  final int? level;

  final BatteryChargeStatus status;

  /// See [BatteryChargeStatus.isCharging].
  bool? get isCharging => status.isCharging;

  @override
  List<Object?> get props => [level, status];

  @override
  String toString() => 'BatteryReading(${level ?? '?'}%, ${status.name})';
}
