import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';

/// Port to the platform's battery state.
///
/// Event-driven: an implementation starts watching when [readings] gets its
/// first listener — and then reports the current state at once — and stops
/// when the last listener leaves. It never polls, and it only reports a
/// reading that differs from the previous one.
abstract interface class BatteryMonitor {
  /// Broadcast. Readings made while nobody listens are not replayed.
  Stream<BatteryReading> get readings;
}

/// The monitor of a platform with nothing to report (a unit test on the host,
/// a device without the channel): it never says anything, and diagnostics are
/// published without the battery.
final class SilentBatteryMonitor implements BatteryMonitor {
  const SilentBatteryMonitor();

  @override
  Stream<BatteryReading> get readings => const Stream<BatteryReading>.empty();
}
