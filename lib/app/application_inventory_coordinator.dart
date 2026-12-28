import 'dart:async';

import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/features/application_inventory/domain/application_inventory_reporter.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';

/// Tells the [ApplicationInventoryReporter] what it needs to know:
///
/// ```text
/// session READY / anything else   ──> start() / stop()
/// a Device JWT installed          ──> onLogin()
/// the /devices socket back        ──> onBackendReachable()
/// the app in the foreground again ──> onAppResumed()
/// ```
///
/// It only listens, like `DiagnosticsCoordinator`. The remote session,
/// signaling, WebRTC, the screen and the accessibility service do not know it
/// exists, so an inventory that fails cannot affect an assistance.
class ApplicationInventoryCoordinator {
  ApplicationInventoryCoordinator({
    required DeviceSessionBloc sessionBloc,
    required DeviceRealtimeBloc realtimeBloc,
    required DeviceLoginEvents loginEvents,
    required ApplicationInventoryReporter reporter,
  }) : _sessionBloc = sessionBloc,
       _realtimeBloc = realtimeBloc,
       _loginEvents = loginEvents,
       _reporter = reporter;

  final DeviceSessionBloc _sessionBloc;
  final DeviceRealtimeBloc _realtimeBloc;
  final DeviceLoginEvents _loginEvents;
  final ApplicationInventoryReporter _reporter;

  final List<StreamSubscription<void>> _subscriptions = [];
  bool _ready = false;
  bool _socketUp = false;

  void start() {
    _socketUp = _realtimeBloc.state is DeviceRealtimeConnected;
    // The current state counts, not only future transitions.
    _onSessionState(_sessionBloc.state);
    _subscriptions.addAll([
      _sessionBloc.stream.listen(_onSessionState),
      _realtimeBloc.stream.listen(_onRealtimeState),
      _loginEvents.logins.listen((_) => _reporter.onLogin()),
    ]);
  }

  void onAppResumed() => _reporter.onAppResumed();

  void _onSessionState(DeviceSessionState state) {
    final ready = state is DeviceSessionReady;
    if (ready == _ready) return;
    _ready = ready;
    ready ? _reporter.start() : _reporter.stop();
  }

  void _onRealtimeState(DeviceRealtimeState state) {
    // Only the step up counts, not the second `Connected` that
    // `device:connected` brings.
    final up = state is DeviceRealtimeConnected;
    final cameUp = up && !_socketUp;
    _socketUp = up;
    if (cameUp) _reporter.onBackendReachable();
  }

  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _reporter.close();
  }
}
