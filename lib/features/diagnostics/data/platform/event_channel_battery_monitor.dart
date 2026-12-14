import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/battery_monitor.dart';

/// [BatteryMonitor] over the Android `BatteryStatusChannel`
/// (`ACTION_BATTERY_CHANGED`).
///
/// The platform side registers its receiver when this stream gets its first
/// listener — reporting the current state at once — and unregisters it when
/// the last one leaves. An event it cannot read is dropped, and a platform
/// error ends nothing: the channel goes silent and diagnostics are published
/// without the battery.
class EventChannelBatteryMonitor implements BatteryMonitor {
  EventChannelBatteryMonitor({
    EventChannel channel = const EventChannel(channelName),
  }) : _readings = channel
           .receiveBroadcastStream()
           .handleError(
             (Object error) => _log(
               'the platform stopped reporting the battery '
               '(${error.runtimeType})',
             ),
           )
           .map(parseBatteryEvent)
           .where((reading) => reading != null)
           .cast<BatteryReading>();

  static const String channelName = 'remote_control_device/battery';

  final Stream<BatteryReading> _readings;

  @override
  Stream<BatteryReading> get readings => _readings;

  static void _log(String message) {
    if (kDebugMode) developer.log(message, name: 'diagnostics');
  }
}

/// Reads one platform event:
///
/// ```text
/// { present: bool, level: int, scale: int, status: charging|discharging|notCharging|full|unknown }
/// ```
///
/// The percentage is `level * 100 ~/ scale`, the formula Android's own
/// Settings uses. It is unknown (`null`) — never `0` — when there is no
/// battery, when either value is missing (`-1`) or not an integer, when the
/// scale is not positive, or when the level is outside `0..scale`. A device
/// without a battery has no charging state either.
///
/// Anything that is not a map is `null` and dropped.
@visibleForTesting
BatteryReading? parseBatteryEvent(Object? event) {
  if (event is! Map) return null;
  if (event['present'] == false) return BatteryReading.unknown;

  final level = event['level'];
  final scale = event['scale'];
  final percent =
      level is int && scale is int && scale > 0 && level >= 0 && level <= scale
      ? level * 100 ~/ scale
      : null;

  final status = switch (event['status']) {
    'charging' => BatteryChargeStatus.charging,
    'discharging' => BatteryChargeStatus.discharging,
    'notCharging' => BatteryChargeStatus.notCharging,
    'full' => BatteryChargeStatus.full,
    _ => BatteryChargeStatus.unknown,
  };
  return BatteryReading(level: percent, status: status);
}
