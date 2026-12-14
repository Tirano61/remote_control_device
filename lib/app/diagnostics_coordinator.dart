import 'dart:async';

import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';
import 'package:remote_control_device/features/diagnostics/domain/diagnostics_reporter.dart';

/// Tells the [DiagnosticsReporter] what it needs to know, and nothing more:
///
/// ```text
/// session READY              ──> start()   a new generation, one publication
///                                          owed
/// session anything else      ──> stop()    (refused, unavailable, enrolling
///                                          again, a new attempt)
/// a Device JWT installed     ──> onLogin()
/// the /devices socket back   ──> onBackendReachable()
///   (Connected after not being connected)
/// ```
///
/// It listens to the realtime channel and never acts on it. It does not know
/// the remote session, signaling, WebRTC, the screen or the accessibility
/// service exist, and none of them know about it: diagnostics are secondary
/// information and must not be able to delay, suspend or authorise any of
/// them.
///
/// The socket coming back is used rather than Android's network callback
/// (Prompt 46) on purpose. That callback already starts the reconnection; the
/// socket being accepted proves the backend is reachable and the Device JWT
/// valid, and by then the authority's REST reads are leaving — the reporter's
/// settle delay keeps the publication behind them.
class DiagnosticsCoordinator {
  DiagnosticsCoordinator({
    required DeviceSessionBloc sessionBloc,
    required DeviceRealtimeBloc realtimeBloc,
    required DeviceLoginEvents loginEvents,
    required DiagnosticsReporter reporter,
  }) : _sessionBloc = sessionBloc,
       _realtimeBloc = realtimeBloc,
       _loginEvents = loginEvents,
       _reporter = reporter;

  final DeviceSessionBloc _sessionBloc;
  final DeviceRealtimeBloc _realtimeBloc;
  final DeviceLoginEvents _loginEvents;
  final DiagnosticsReporter _reporter;

  StreamSubscription<DeviceSessionState>? _sessionSubscription;
  StreamSubscription<DeviceRealtimeState>? _realtimeSubscription;
  StreamSubscription<void>? _loginSubscription;

  bool _ready = false;
  bool _socketUp = false;

  void start() {
    _socketUp = _realtimeBloc.state is DeviceRealtimeConnected;
    // The current state counts, not only future transitions.
    _onSessionState(_sessionBloc.state);
    _sessionSubscription = _sessionBloc.stream.listen(_onSessionState);
    _realtimeSubscription = _realtimeBloc.stream.listen(_onRealtimeState);
    _loginSubscription = _loginEvents.logins.listen((_) => _reporter.onLogin());
  }

  void _onSessionState(DeviceSessionState state) {
    final ready = state is DeviceSessionReady;
    if (ready == _ready) return;
    _ready = ready;
    if (ready) {
      _reporter.start();
    } else {
      _reporter.stop();
    }
  }

  void _onRealtimeState(DeviceRealtimeState state) {
    // Only the step up counts: from not connected (first connection,
    // reconnection, an overdue heartbeat answered again) to connected — not
    // the second `Connected` that `device:connected` brings.
    final up = state is DeviceRealtimeConnected;
    final cameUp = up && !_socketUp;
    _socketUp = up;
    if (cameUp) _reporter.onBackendReachable();
  }

  Future<void> dispose() async {
    await _sessionSubscription?.cancel();
    await _realtimeSubscription?.cancel();
    await _loginSubscription?.cancel();
    _sessionSubscription = null;
    _realtimeSubscription = null;
    _loginSubscription = null;
    await _reporter.close();
  }
}
