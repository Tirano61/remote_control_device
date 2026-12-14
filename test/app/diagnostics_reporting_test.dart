import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/diagnostics_coordinator.dart';
import 'package:remote_control_device/app/remote_session_coordinator.dart';
import 'package:remote_control_device/app/signaling_coordinator.dart';
import 'package:remote_control_device/app/support_coordinator.dart';
import 'package:remote_control_device/app/webrtc_coordinator.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/domain/entities/device_credentials.dart';
import 'package:remote_control_device/features/device/domain/entities/device_session.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_client.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';
import 'package:remote_control_device/features/device/domain/realtime/heartbeat_watchdog.dart';
import 'package:remote_control_device/features/device/domain/realtime/realtime_heartbeat_policy.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/check_device_status.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/domain/usecases/suspend_device_authorization.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';
import 'package:remote_control_device/features/diagnostics/domain/diagnostics_reporter.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/usecases/publish_device_diagnostics.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';
import 'package:remote_control_device/features/signaling/presentation/bloc/signaling/signaling_bloc.dart';
import 'package:remote_control_device/features/support/domain/usecases/accept_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/cancel_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/load_current_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/reject_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/request_support.dart';
import 'package:remote_control_device/features/support/presentation/bloc/support/support_bloc.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_connection_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_data_channel_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';

import '../fakes/device_fakes.dart';
import '../fakes/diagnostics_fakes.dart';
import '../fakes/manual_timers.dart';
import '../fakes/realtime_fakes.dart';
import '../fakes/remote_control_fakes.dart';
import '../fakes/remote_session_fakes.dart';
import '../fakes/screen_capture_fakes.dart';
import '../fakes/signaling_fakes.dart';
import '../fakes/support_fakes.dart';
import '../fakes/webrtc_fakes.dart';

const RealtimeHeartbeatPolicy policy1010 = RealtimeHeartbeatPolicy(
  pingInterval: Duration(seconds: 10),
  pingTimeout: Duration(seconds: 10),
);

Duration s(num value) => Duration(milliseconds: (value * 1000).round());

BatteryReading charging(int level) =>
    BatteryReading(level: level, status: BatteryChargeStatus.charging);
BatteryReading discharging(int level) =>
    BatteryReading(level: level, status: BatteryChargeStatus.discharging);

/// The real repository reports a login whose token it installed; the fake one
/// does the installing, so this adds the report.
class _ReportingAuthRepository extends FakeDeviceAuthRepository {
  _ReportingAuthRepository({
    required DeviceTokenStore super.tokenStore,
    required this.events,
  });

  final DeviceLoginEvents events;

  @override
  Future<Result<DeviceSession>> login(DeviceCredentials credentials) async {
    final epoch = tokenStore!.epoch;
    final result = await super.login(credentials);
    if (result is Ok<DeviceSession> && tokenStore!.epoch == epoch) {
      events.report();
    }
    return result;
  }
}

/// Prompt 48, end to end: diagnostics published by the real reporter and
/// coordinator alongside every real bloc and coordinator of the application.
/// The socket, REST, the peer, the capture, the accessibility service, the
/// battery and `POST /device/diagnostics` are faked; every deadline runs on one
/// [ManualTimers].
void main() {
  late FakeDeviceRealtimeClient client;
  late FakeSupportRepository supportRepository;
  late FakeRemoteSessionRepository remoteSessionRepository;
  late FakeWebRtcPeerConnectionFactory peerFactory;
  late FakeScreenCaptureClient screenCapture;
  late FakeRemoteControlAccessibilityClient accessibility;
  late DeviceCredentialRevocation credentialRevocation;
  late DeviceLoginEvents loginEvents;
  late ManualTimers timers;
  late _ReportingAuthRepository authRepository;
  late FakeDeviceDiagnosticsRepository diagnostics;
  late FakeBatteryMonitor battery;
  late List<String> diagnosticsLog;

  late DeviceSessionBloc sessionBloc;
  late DeviceRealtimeBloc realtimeBloc;
  late RemoteSessionBloc remoteSessionBloc;
  late SignalingBloc signalingBloc;
  late WebRtcSessionBloc webRtcBloc;

  /// What the REST side had done when each publication left.
  late List<({int sessionReads, int supportReads})> atPublication;

  late List<Future<void> Function()> disposers;

  setUp(() {
    client = FakeDeviceRealtimeClient();
    final storage = FakeDeviceCredentialsStorage(testCredentials);
    final tokenStore = InMemoryDeviceTokenStore();
    loginEvents = DeviceLoginEvents();
    authRepository = _ReportingAuthRepository(
      tokenStore: tokenStore,
      events: loginEvents,
    );
    supportRepository = FakeSupportRepository();
    remoteSessionRepository = FakeRemoteSessionRepository();
    peerFactory = FakeWebRtcPeerConnectionFactory();
    screenCapture = FakeScreenCaptureClient();
    accessibility = FakeRemoteControlAccessibilityClient();
    credentialRevocation = DeviceCredentialRevocation();
    timers = ManualTimers();
    diagnostics = FakeDeviceDiagnosticsRepository();
    battery = FakeBatteryMonitor(discharging(78));
    diagnosticsLog = [];
    atPublication = [];
    diagnostics.onPublish = () => atPublication.add((
      sessionReads: remoteSessionRepository.currentCount,
      supportReads: supportRepository.currentCount,
    ));
    final watchdog = HeartbeatWatchdog(
      timerFactory: timers.factory,
      monotonicClock: () => timers.now,
      wallClock: () => DateTime.utc(2026, 12, 14).add(timers.now),
    );

    final loadDeviceCredentials = LoadDeviceCredentials(storage);
    final authenticateDevice = AuthenticateDevice(authRepository);

    sessionBloc = DeviceSessionBloc(
      loadDeviceCredentials: loadDeviceCredentials,
      authenticateDevice: authenticateDevice,
      checkDeviceStatus: CheckDeviceStatus(authRepository),
      suspendDeviceAuthorization: SuspendDeviceAuthorization(authRepository),
      timerFactory: timers.factory,
    );
    realtimeBloc = DeviceRealtimeBloc(
      client: client,
      tokenStore: tokenStore,
      renewDeviceToken: RenewDeviceToken(
        loadDeviceCredentials: loadDeviceCredentials,
        authenticateDevice: authenticateDevice,
      ),
      reauthRetryDelay: const Duration(milliseconds: 20),
      timerFactory: timers.factory,
      clock: () => DateTime.utc(2026, 12, 14).add(timers.now),
      heartbeatWatchdog: watchdog,
    );
    final supportBloc = SupportBloc(
      requestSupport: RequestSupport(supportRepository),
      loadCurrentSupportRequest: LoadCurrentSupportRequest(supportRepository),
      acceptSupportRequest: AcceptSupportRequest(supportRepository),
      rejectSupportRequest: RejectSupportRequest(supportRepository),
      cancelSupportRequest: CancelSupportRequest(supportRepository),
    );
    remoteSessionBloc = RemoteSessionBloc(
      loadCurrentRemoteSession: LoadCurrentRemoteSession(
        remoteSessionRepository,
      ),
      closeRemoteSession: CloseRemoteSession(remoteSessionRepository),
      endedSessionStore: FakeEndedRemoteSessionStore(),
      timerFactory: timers.factory,
    );
    signalingBloc = SignalingBloc(client: client);
    webRtcBloc = WebRtcSessionBloc(
      peerConnectionFactory: peerFactory,
      signaling: signalingBloc,
      iceConfiguration: const WebRtcIceConfiguration.none(),
      screenCapture: screenCapture,
      remoteControl: accessibility,
      timerFactory: timers.factory,
      channelLiveness: watchdog,
    );

    final realtimeCoordinator = DeviceRealtimeCoordinator(
      sessionBloc: sessionBloc,
      realtimeBloc: realtimeBloc,
      credentialRevocation: credentialRevocation,
    )..start();
    final supportCoordinator = SupportCoordinator(
      realtimeClient: client,
      realtimeBloc: realtimeBloc,
      sessionBloc: sessionBloc,
      supportBloc: supportBloc,
    )..start();
    final remoteSessionCoordinator = RemoteSessionCoordinator(
      realtimeClient: client,
      realtimeBloc: realtimeBloc,
      sessionBloc: sessionBloc,
      supportBloc: supportBloc,
      remoteSessionBloc: remoteSessionBloc,
    )..start();
    final signalingCoordinator = SignalingCoordinator(
      realtimeBloc: realtimeBloc,
      remoteSessionBloc: remoteSessionBloc,
      signalingBloc: signalingBloc,
    )..start();
    final webRtcCoordinator = WebRtcCoordinator(
      signalingBloc: signalingBloc,
      remoteSessionBloc: remoteSessionBloc,
      webRtcBloc: webRtcBloc,
    )..start();
    final diagnosticsCoordinator = DiagnosticsCoordinator(
      sessionBloc: sessionBloc,
      realtimeBloc: realtimeBloc,
      loginEvents: loginEvents,
      reporter: DiagnosticsReporter(
        publish: PublishDeviceDiagnostics(
          appBuild: FakeAppBuildSource(),
          repository: diagnostics,
        ),
        batteryMonitor: battery,
        timerFactory: timers.factory,
        clock: () => timers.now,
        log: diagnosticsLog.add,
      ),
    )..start();

    disposers = [
      diagnosticsCoordinator.dispose,
      webRtcCoordinator.dispose,
      signalingCoordinator.dispose,
      remoteSessionCoordinator.dispose,
      supportCoordinator.dispose,
      realtimeCoordinator.dispose,
      credentialRevocation.dispose,
      loginEvents.dispose,
      webRtcBloc.close,
      signalingBloc.close,
      remoteSessionBloc.close,
      supportBloc.close,
      realtimeBloc.close,
      sessionBloc.close,
      battery.close,
    ];
  });

  tearDown(() async {
    for (final dispose in disposers) {
      await dispose();
    }
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> elapse(Duration duration) async {
    timers.elapse(duration);
    await settle();
  }

  /// Time passing on a healthy socket: a `PING` every 5 s, so the heartbeat
  /// watchdog never suspends the remote session's authority.
  Future<void> elapseWithHeartbeats(Duration duration) async {
    var left = duration;
    while (left > Duration.zero) {
      final step = left < s(5) ? left : s(5);
      await elapse(step);
      await client.emit(const RealtimeHeartbeat());
      await settle();
      left -= step;
    }
  }

  Future<void> connectSocket() async {
    await client.emit(const RealtimeConnected(heartbeat: policy1010));
    await settle();
  }

  /// The app starts, logs in, is READY and its socket is accepted.
  Future<void> ready() async {
    sessionBloc.add(const DeviceSessionStarted());
    await settle();
    expect(sessionBloc.state, isA<DeviceSessionReady>());
    await connectSocket();
  }

  Future<bool> tapRuns(FakeWebRtcDataChannel channel, String id) async {
    final before = accessibility.taps.length;
    channel.pushTap(id);
    await settle();
    return accessibility.taps.length > before;
  }

  /// Socket up, room joined, peer connected, control channel open, screen
  /// shared and transmitted, session ACTIVE.
  Future<(FakeWebRtcPeerConnection, FakeWebRtcDataChannel)>
  reachActiveAssistance() async {
    remoteSessionRepository.currentResult = connectingRemoteSession;
    await ready();
    await client.deliver(offerReceived());
    await settle();
    final peer = peerFactory.last;
    peer.pushConnectionState(WebRtcConnectionState.connected);
    final channel = peer.pushDataChannel();
    await settle();
    channel.pushState(WebRtcDataChannelState.open);
    await settle();
    remoteSessionRepository.currentResult = activatedRemoteSession;
    await client.emit(
      const RealtimeRemoteSessionActivated(testRemoteSessionId),
    );
    await settle();
    expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
    expect(screenCapture.transmitting, isTrue);
    expect(await tapRuns(channel, 'before'), isTrue);
    return (peer, channel);
  }

  bool authorityConfirmed() {
    final state = remoteSessionBloc.state;
    return state is RemoteSessionLive &&
        state.authority == RemoteSessionAuthority.confirmed;
  }

  test('A, 15, 36-37. READY: one publication, after the session\'s REST '
      'reads, with no screen, no consent and no accessibility', () async {
    await ready();
    expect(diagnostics.published, isEmpty);

    await elapse(s(5));
    expect(diagnostics.published, hasLength(1));
    final sent = diagnostics.published.single;
    expect(sent.appVersion, '1.4.0');
    expect(sent.appBuildNumber, '42');
    expect(sent.batteryLevel, 78);
    expect(sent.isCharging, isFalse);
    expect(atPublication.single.sessionReads, greaterThanOrEqualTo(1),
        reason: 'the authority is read first');
    expect(atPublication.single.supportReads, greaterThanOrEqualTo(1));

    // Nothing of the assistance machinery was needed or touched.
    expect(screenCapture.dialogs, isEmpty);
    expect(screenCapture.isActive, isFalse);
    expect(accessibility.taps, isEmpty);
    expect(peerFactory.created, isEmpty);
    expect(client.joinedSessionIds, isEmpty);
    expect(remoteSessionRepository.closedIds, isEmpty);

    await elapse(const Duration(hours: 2));
    expect(diagnostics.published, hasLength(1), reason: 'no timer of its own');
  });

  test('not READY: nothing is published (enrollment, refusal, unavailable)',
      () async {
    authRepository.loginResult = loginUnreachable;
    sessionBloc.add(const DeviceSessionStarted());
    await settle();
    expect(sessionBloc.state, isA<DeviceSessionAuthenticationUnavailable>());
    await elapse(s(4));
    expect(diagnostics.published, isEmpty);
    expect(battery.isWatching, isFalse);
  });

  test('F, 25-26. Wi-Fi cut: the publication fails and is kept; when the '
      'socket is back the latest reading goes once, behind the authority read',
      () async {
    await ready();
    await elapse(s(5));
    expect(diagnostics.published, hasLength(1));

    // Wi-Fi gone.
    client.phase = RealtimeTransportPhase.waiting;
    await client.emit(const RealtimeDisconnected());
    diagnostics.answers.add(const DiagnosticsFailed(NetworkFailure()));
    await battery.report(charging(78));
    await elapse(s(60));
    expect(diagnostics.published, hasLength(2), reason: 'tried, and failed');
    await battery.report(charging(80));
    await elapse(s(30));

    // Wi-Fi back: the socket is accepted, the authority is read, and the
    // owed publication follows.
    final readsBefore = remoteSessionRepository.currentCount;
    client.phase = RealtimeTransportPhase.connected;
    await connectSocket();
    expect(remoteSessionRepository.currentCount, greaterThan(readsBefore));
    expect(diagnostics.published, hasLength(2), reason: 'not at once');

    // Duplicate signals of the same return add nothing. The publication
    // waits for the settle delay and for a minute since the failed attempt
    // (at 65 s): it leaves at 125 s.
    await connectSocket();
    await elapse(s(5));
    expect(diagnostics.published, hasLength(2));
    await elapse(s(25));
    expect(diagnostics.published, hasLength(3));
    expect(diagnostics.published.last.isCharging, isTrue);
    expect(diagnostics.published.last.batteryLevel, 80);
    expect(atPublication.last.sessionReads, greaterThan(readsBefore));

    await elapse(const Duration(hours: 1));
    expect(diagnostics.published, hasLength(3));
  });

  test('H. the socket\'s Device JWT expired: the renewal is a login, and one '
      'publication follows it', () async {
    await ready();
    await elapse(s(5));
    await elapse(s(600));
    final logins = authRepository.loginCount;

    await client.emit(const RealtimeDisconnected());
    await client.emit(const RealtimeHandshakeRejected());
    await settle();
    await elapse(s(1));
    expect(authRepository.loginCount, logins + 1, reason: 'one renewal');
    await connectSocket();

    await elapse(s(5));
    expect(diagnostics.published, hasLength(2));
    await elapse(const Duration(hours: 1));
    expect(diagnostics.published, hasLength(2));
  });

  test('I. credential revoked: the renewal is refused, the session withdraws, '
      'nothing more is published and the battery is no longer watched',
      () async {
    await ready();
    await elapse(s(5));
    expect(battery.isWatching, isTrue);

    authRepository.loginResult = loginRejected;
    await client.emit(const RealtimeServerDisconnected());
    await settle();
    await elapse(s(1));
    expect(sessionBloc.state, isA<DeviceSessionCredentialRefused>());
    expect(battery.isWatching, isFalse);

    await battery.report(charging(5));
    await elapse(const Duration(hours: 1));
    expect(diagnostics.published, hasLength(1));
    expect(timers.pending.where((t) => t.dueAt > timers.now), isEmpty);
  });

  test('33-34. refused, then enrolled again: the old generation\'s late '
      'answer changes nothing; the new one publishes its own', () async {
    await ready();
    diagnostics.hold = true;
    await elapse(s(5));
    expect(diagnostics.published, hasLength(1));

    // The credential is refused while the publication is on the wire.
    credentialRevocation.report();
    await settle();
    expect(sessionBloc.state, isA<DeviceSessionCredentialRefused>());
    sessionBloc.add(const DeviceSessionReEnrollmentRequested());
    await settle();
    authRepository.loginResult = Ok(testRenewedSession);
    sessionBloc.add(const DeviceSessionEnrollmentCompleted());
    await settle();
    expect(sessionBloc.state, isA<DeviceSessionReady>());

    // The old answer lands: a failure that would have halted the old one.
    diagnostics.release(const DiagnosticsFailed(AuthFailure()));
    await settle();
    diagnostics.hold = false;
    await elapse(s(60));
    expect(diagnostics.published, hasLength(2),
        reason: 'the new generation publishes, a minute after the last');
    expect(diagnostics.maxInFlight, 1);
  });

  test('38, 41-43. during an active assistance: a publication touches nothing '
      'of it; heartbeats, commands and signaling publish nothing', () async {
    final (peer, channel) = await reachActiveAssistance();
    await elapse(s(5));
    final published = diagnostics.published.length;
    expect(published, 1);

    // A minute of heartbeats and remote commands.
    for (var i = 0; i < 6; i++) {
      await client.emit(const RealtimeHeartbeat());
      expect(await tapRuns(channel, 'tap $i'), isTrue);
      await elapse(s(10));
    }
    expect(diagnostics.published, hasLength(published));

    // A publication on the wire while the peer fails and the web recovers
    // it: the recovery offer is answered, with the same capture.
    diagnostics.hold = true;
    await battery.report(charging(78));
    await elapseWithHeartbeats(s(60));
    expect(diagnostics.published, hasLength(published + 1));
    expect(diagnostics.inFlight, 1);
    expect(authorityConfirmed(), isTrue);
    final answers = client.sentAnswers.length;
    peer.pushConnectionState(WebRtcConnectionState.failed);
    await settle();
    await client.deliver(offerReceived(sdp: testSecondOfferSdp));
    await settle();
    expect(client.sentAnswers.length, greaterThan(answers));
    final recovered = peerFactory.last;
    expect(recovered, isNot(same(peer)));
    recovered.pushConnectionState(WebRtcConnectionState.connected);
    final recoveredChannel = recovered.pushDataChannel();
    await settle();
    recoveredChannel.pushState(WebRtcDataChannelState.open);
    await settle();
    expect(await tapRuns(recoveredChannel, 'recovered'), isTrue);
    diagnostics.release();
    await settle();

    expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
    expect(authorityConfirmed(), isTrue);
    expect(screenCapture.transmitting, isTrue);
    expect(screenCapture.dialogs, [testRemoteSessionId], reason: 'no dialog');
    expect(remoteSessionRepository.closedIds, isEmpty);
    expect(recovered.isClosed, isFalse);
  });

  test('39. the assistance ends: diagnostics carry on and reopen nothing',
      () async {
    final (peer, _) = await reachActiveAssistance();
    await elapse(s(5));

    await client.emit(
      const RealtimeRemoteSessionClosed(
        testRemoteSessionId,
        endedBy: 'TECHNICIAN',
      ),
    );
    await settle();
    expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));

    await battery.report(charging(78));
    await elapse(s(60));
    expect(diagnostics.published, hasLength(2));
    expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
    expect(screenCapture.isActive, isFalse);
    expect(peer.isClosed, isTrue);
  });

  test('44. nothing the reporter logs carries a credential or a token',
      () async {
    diagnostics.answers.addAll([
      const DiagnosticsFailed(NetworkFailure()),
      const DiagnosticsRateLimited(Duration(seconds: 90)),
    ]);
    await ready();
    await elapse(s(5));
    for (var i = 0; i < 10; i++) {
      await elapse(s(60));
    }
    await client.emit(const RealtimeDisconnected());
    await client.emit(const RealtimeHandshakeRejected());
    await elapse(s(1));
    await connectSocket();
    await elapse(s(60));

    expect(diagnosticsLog, isNotEmpty);
    for (final line in diagnosticsLog) {
      for (final secret in [
        testDeviceJwt,
        testRenewedSession.token,
        testDeviceSecret,
        testDeviceId,
        testPublicId,
        'Bearer',
      ]) {
        expect(line, isNot(contains(secret)), reason: line);
      }
    }
  });
}
