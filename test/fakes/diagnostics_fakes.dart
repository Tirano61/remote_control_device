import 'dart:async';

import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/repositories/device_diagnostics_repository.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/app_build_source.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/battery_monitor.dart';

const AppBuildInfo testAppBuild = AppBuildInfo(
  version: '1.4.0',
  buildNumber: '42',
);

/// Records every publication and answers from a script.
///
/// With [hold] set, each publication waits for the test to complete it — the
/// only way to act while one is on the wire.
class FakeDeviceDiagnosticsRepository implements DeviceDiagnosticsRepository {
  FakeDeviceDiagnosticsRepository();

  final List<DeviceDiagnostics> published = [];

  /// Answers consumed in order; when empty, the publication is applied.
  final List<DiagnosticsPublication> answers = [];

  bool hold = false;
  final List<Completer<DiagnosticsPublication>> held = [];

  /// Publications started and not answered yet.
  int inFlight = 0;
  int maxInFlight = 0;

  /// Called as each publication starts: lets a test record what else had
  /// happened by then.
  void Function()? onPublish;

  @override
  Future<DiagnosticsPublication> publish(DeviceDiagnostics diagnostics) async {
    published.add(diagnostics);
    onPublish?.call();
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      if (hold) {
        final completer = Completer<DiagnosticsPublication>();
        held.add(completer);
        return await completer.future;
      }
      if (answers.isNotEmpty) return answers.removeAt(0);
      return DiagnosticsPublished(sent: diagnostics, applied: true);
    } finally {
      inFlight--;
    }
  }

  /// Answers the oldest held publication.
  void release([DiagnosticsPublication? answer]) {
    final completer = held.removeAt(0);
    completer.complete(
      answer ?? DiagnosticsPublished(sent: published.last, applied: true),
    );
  }
}

class FakeAppBuildSource implements AppBuildSource {
  FakeAppBuildSource([this.info = testAppBuild]);

  AppBuildInfo info;
  int readCount = 0;

  @override
  Future<AppBuildInfo> read() async {
    readCount++;
    return info;
  }
}

/// Android's `ACTION_BATTERY_CHANGED`, as the platform channel reports it:
/// the current reading as soon as somebody listens, then one per change.
class FakeBatteryMonitor implements BatteryMonitor {
  FakeBatteryMonitor([this.current = BatteryReading.unknown]);

  /// What a new listener hears at once.
  BatteryReading current;

  /// When `false`, a new listener hears nothing until [report].
  bool replayOnListen = true;

  int listenCount = 0;
  int cancelCount = 0;

  late final StreamController<BatteryReading> _controller =
      StreamController<BatteryReading>.broadcast(
        onListen: () {
          listenCount++;
          if (replayOnListen) {
            scheduleMicrotask(() => _controller.add(current));
          }
        },
        onCancel: () => cancelCount++,
      );

  bool get isWatching => _controller.hasListener;

  @override
  Stream<BatteryReading> get readings => _controller.stream;

  Future<void> report(BatteryReading reading) async {
    current = reading;
    _controller.add(reading);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> close() => _controller.close();
}
