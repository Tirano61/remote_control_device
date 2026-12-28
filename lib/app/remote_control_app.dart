import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:remote_control_device/app/app_dependencies.dart';
import 'package:remote_control_device/app/app_theme.dart';
import 'package:remote_control_device/app/application_inventory_coordinator.dart';
import 'package:remote_control_device/app/device_gate.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/diagnostics_coordinator.dart';
import 'package:remote_control_device/app/remote_session_coordinator.dart';
import 'package:remote_control_device/app/signaling_coordinator.dart';
import 'package:remote_control_device/app/support_coordinator.dart';
import 'package:remote_control_device/app/webrtc_coordinator.dart';
import 'package:remote_control_device/core/async/android_elapsed_realtime_clock.dart';
import 'package:remote_control_device/features/application_inventory/domain/application_inventory_reporter.dart';
import 'package:remote_control_device/features/device/domain/realtime/heartbeat_watchdog.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';
import 'package:remote_control_device/features/diagnostics/domain/diagnostics_reporter.dart';
import 'package:remote_control_device/features/remote_control/presentation/bloc/remote_control_accessibility/remote_control_accessibility_bloc.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';
import 'package:remote_control_device/features/signaling/presentation/bloc/signaling/signaling_bloc.dart';
import 'package:remote_control_device/features/support/presentation/bloc/support/support_bloc.dart';
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';

/// Holds the application-wide blocs and the coordinators that keep them in
/// step.
///
/// They are created here rather than by `BlocProvider.create` because each
/// coordinator needs several of them at once, and because closing them in
/// [State.dispose] is what releases the socket when the app goes away.
class RemoteControlApp extends StatefulWidget {
  const RemoteControlApp({required this.dependencies, super.key});

  final AppDependencies dependencies;

  @override
  State<RemoteControlApp> createState() => _RemoteControlAppState();
}

class _RemoteControlAppState extends State<RemoteControlApp>
    with WidgetsBindingObserver {
  /// One watchdog for the one `/devices` socket. The realtime bloc feeds it
  /// (connections, PINGs, losses) and acts on it; the WebRTC bloc asks it,
  /// right before a command runs, whether the heartbeat still vouches for the
  /// authority (see `RealtimeLiveness`), and takes from it the evidence the
  /// screen's native lease runs on (see `HeartbeatEvidenceSource`).
  late final HeartbeatWatchdog _heartbeatWatchdog;
  late final DeviceSessionBloc _sessionBloc;
  late final DeviceRealtimeBloc _realtimeBloc;
  late final SupportBloc _supportBloc;
  late final RemoteSessionBloc _remoteSessionBloc;
  late final SignalingBloc _signalingBloc;
  late final WebRtcSessionBloc _webRtcBloc;
  late final RemoteControlAccessibilityBloc _remoteControlAccessibilityBloc;
  late final DeviceRealtimeCoordinator _realtimeCoordinator;
  late final SupportCoordinator _supportCoordinator;
  late final RemoteSessionCoordinator _remoteSessionCoordinator;
  late final SignalingCoordinator _signalingCoordinator;
  late final WebRtcCoordinator _webRtcCoordinator;
  late final DiagnosticsCoordinator _diagnosticsCoordinator;
  late final ApplicationInventoryCoordinator _inventoryCoordinator;

  @override
  void initState() {
    super.initState();
    final dependencies = widget.dependencies;
    WidgetsBinding.instance.addObserver(this);
    _heartbeatWatchdog = HeartbeatWatchdog(
      tolerance: dependencies.config.realtimeHeartbeatTolerance,
      // The clock the native transmission lease runs on. Without it no
      // evidence is offered, and the screen is never transmitted.
      elapsedRealtimeClock: androidElapsedRealtimeClock(),
    );

    _sessionBloc = DeviceSessionBloc(
      loadDeviceCredentials: dependencies.loadDeviceCredentials,
      authenticateDevice: dependencies.authenticateDevice,
      checkDeviceStatus: dependencies.checkDeviceStatus,
      suspendDeviceAuthorization: dependencies.suspendDeviceAuthorization,
    );
    _realtimeBloc = DeviceRealtimeBloc(
      client: dependencies.realtimeClient,
      tokenStore: dependencies.tokenStore,
      renewDeviceToken: dependencies.renewDeviceToken,
      reauthRetryDelay: dependencies.config.realtimeReauthRetryDelay,
      recoveryBackoff: dependencies.config.realtimeRecoveryBackoff,
      stableConnectionPeriod:
          dependencies.config.realtimeStableConnectionPeriod,
      heartbeatWatchdog: _heartbeatWatchdog,
      // Only to start a connection attempt as soon as Android has a network
      // again; the handshake and the REST read after it still decide.
      networkMonitor: dependencies.networkMonitor,
    );
    _supportBloc = SupportBloc(
      requestSupport: dependencies.requestSupport,
      loadCurrentSupportRequest: dependencies.loadCurrentSupportRequest,
      acceptSupportRequest: dependencies.acceptSupportRequest,
      rejectSupportRequest: dependencies.rejectSupportRequest,
      cancelSupportRequest: dependencies.cancelSupportRequest,
    );
    _remoteSessionBloc = RemoteSessionBloc(
      loadCurrentRemoteSession: dependencies.loadCurrentRemoteSession,
      closeRemoteSession: dependencies.closeRemoteSession,
      endedSessionStore: dependencies.endedRemoteSessionStore,
    );
    // The signaling half of the same socket the realtime bloc holds. It is
    // handed only that port, so it can neither open, close nor observe the
    // connection — it can only join and relay over one that already exists.
    _signalingBloc = SignalingBloc(client: dependencies.signalingClient);
    // The answering end of the peer connection. It is given the signaling bloc
    // as a gateway — two methods, `sendAnswer` and `sendIceCandidate` — and
    // cannot reach the socket, the join, or anything that would let it offer.
    _webRtcBloc = WebRtcSessionBloc(
      peerConnectionFactory: dependencies.peerConnectionFactory,
      signaling: _signalingBloc,
      // The STUN/TURN servers of each peer connection, asked of the backend
      // when an offer is accepted. Servers, not authority.
      iceConfigurations: dependencies.iceConfigurations,
      // The screen, behind its own port. The bloc decides *when* it may be
      // asked for — only while answering an offer for a live remote session —
      // and the client decides how, in which order, and whether the user has
      // to be asked at all.
      screenCapture: dependencies.screenCaptureClient,
      // Where an authorised command ends up. The bloc decides whether it runs;
      // this only carries it out.
      remoteControl: dependencies.remoteControlAccessibility,
      // Asked, not fed: a command arriving after the heartbeat went quiet, and
      // before the suspension reached this bloc, is refused from the clock.
      channelLiveness: _heartbeatWatchdog,
      // And the screen's native lease: opened with the newest heartbeat
      // evidence, renewed with every PING, run out on the Android side by
      // itself when the evidence is too old.
      transmissionEvidence: _heartbeatWatchdog,
    );
    _remoteControlAccessibilityBloc = RemoteControlAccessibilityBloc(
      client: dependencies.remoteControlAccessibility,
    )..add(const RemoteControlAccessibilityStarted());

    _realtimeCoordinator = DeviceRealtimeCoordinator(
      sessionBloc: _sessionBloc,
      realtimeBloc: _realtimeBloc,
      credentialRevocation: dependencies.credentialRevocation,
    )..start();
    _supportCoordinator = SupportCoordinator(
      realtimeClient: dependencies.realtimeClient,
      realtimeBloc: _realtimeBloc,
      sessionBloc: _sessionBloc,
      supportBloc: _supportBloc,
    )..start();
    _remoteSessionCoordinator = RemoteSessionCoordinator(
      realtimeClient: dependencies.realtimeClient,
      realtimeBloc: _realtimeBloc,
      sessionBloc: _sessionBloc,
      supportBloc: _supportBloc,
      remoteSessionBloc: _remoteSessionBloc,
    )..start();
    _signalingCoordinator = SignalingCoordinator(
      realtimeBloc: _realtimeBloc,
      remoteSessionBloc: _remoteSessionBloc,
      signalingBloc: _signalingBloc,
    )..start();
    _webRtcCoordinator = WebRtcCoordinator(
      signalingBloc: _signalingBloc,
      remoteSessionBloc: _remoteSessionBloc,
      webRtcBloc: _webRtcBloc,
    )..start();
    // Secondary, and kept apart: it reads the session, the socket and the
    // logins, and is read by nothing. See `DiagnosticsCoordinator`.
    _diagnosticsCoordinator = DiagnosticsCoordinator(
      sessionBloc: _sessionBloc,
      realtimeBloc: _realtimeBloc,
      loginEvents: dependencies.loginEvents,
      reporter: DiagnosticsReporter(
        publish: dependencies.publishDeviceDiagnostics,
        batteryMonitor: dependencies.batteryMonitor,
        log: _logDiagnostics,
      ),
    )..start();
    // Secondary in the same way: read by nothing.
    _inventoryCoordinator = ApplicationInventoryCoordinator(
      sessionBloc: _sessionBloc,
      realtimeBloc: _realtimeBloc,
      loginEvents: dependencies.loginEvents,
      reporter: ApplicationInventoryReporter(
        applications: dependencies.installedApplications,
        repository: dependencies.deviceApplicationsRepository,
        log: _logInventory,
        // In release builds too: a version the backend's catalog does not
        // match has to be visible in the tablet's log.
        warn: (message) => debugPrint('application inventory: $message'),
      ),
    )..start();

    _sessionBloc.add(const DeviceSessionStarted());
  }

  static void _logDiagnostics(String message) {
    if (kDebugMode) developer.log(message, name: 'diagnostics');
  }

  static void _logInventory(String message) {
    if (kDebugMode) developer.log(message, name: 'applications');
  }

  /// Back in the foreground the tablet may have slept, and the watchdog's
  /// timer (on a clock that stops in deep sleep) may not have run: the age of
  /// the heartbeat is measured again now, before anything else happens.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _heartbeatWatchdog.checkNow();
    _inventoryCoordinator.onAppResumed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // First: no publication starts, and none that lands does anything, once
    // the blocs it reads begin to close.
    _diagnosticsCoordinator.dispose();
    _inventoryCoordinator.dispose();
    _webRtcCoordinator.dispose();
    _signalingCoordinator.dispose();
    _remoteSessionCoordinator.dispose();
    _supportCoordinator.dispose();
    _realtimeCoordinator.dispose();
    // Closing the realtime bloc also disposes the socket, so no connection
    // outlives the session it belonged to. The WebRTC bloc goes first for the
    // same reason applied to the peer connection and to the screen: it closes
    // its channel, its connection and its capture on the way out, so neither a
    // P2P link nor a MediaProjection outlives the application.
    _webRtcBloc.close();
    _remoteControlAccessibilityBloc.close();
    _signalingBloc.close();
    _realtimeBloc.close();
    _remoteSessionBloc.close();
    _supportBloc.close();
    _sessionBloc.close();
    widget.dependencies.credentialRevocation.dispose();
    widget.dependencies.loginEvents.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<DeviceSessionBloc>.value(value: _sessionBloc),
        BlocProvider<DeviceRealtimeBloc>.value(value: _realtimeBloc),
        BlocProvider<SupportBloc>.value(value: _supportBloc),
        BlocProvider<RemoteSessionBloc>.value(value: _remoteSessionBloc),
        // Provided although no widget reads it: it is the seam the WebRTC
        // layer attaches to, and it must live exactly as long as the other
        // application-wide blocs.
        BlocProvider<SignalingBloc>.value(value: _signalingBloc),
        BlocProvider<WebRtcSessionBloc>.value(value: _webRtcBloc),
        BlocProvider<RemoteControlAccessibilityBloc>.value(
          value: _remoteControlAccessibilityBloc,
        ),
      ],
      child: MaterialApp(
        title: 'Asistencia remota',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        home: DeviceGate(dependencies: widget.dependencies),
      ),
    );
  }
}
