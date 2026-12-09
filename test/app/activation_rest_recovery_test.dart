import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/remote_session_coordinator.dart';
import 'package:remote_control_device/app/signaling_coordinator.dart';
import 'package:remote_control_device/app/support_coordinator.dart';
import 'package:remote_control_device/app/webrtc_coordinator.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_client.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';
import 'package:remote_control_device/features/device/domain/realtime/network_availability.dart';
import 'package:remote_control_device/features/device/domain/realtime/heartbeat_watchdog.dart';
import 'package:remote_control_device/features/device/domain/realtime/realtime_heartbeat_policy.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/check_device_status.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/domain/usecases/suspend_device_authorization.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';
import 'package:remote_control_device/features/remote_control/domain/entities/remote_control_error.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_status.dart';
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
import '../fakes/manual_timers.dart';
import '../fakes/realtime_fakes.dart';
import '../fakes/remote_control_fakes.dart';
import '../fakes/remote_session_fakes.dart';
import '../fakes/screen_capture_fakes.dart';
import '../fakes/signaling_fakes.dart';
import '../fakes/support_fakes.dart';
import '../fakes/webrtc_fakes.dart';

/// The backend's heartbeat, as its handshake announces it.
const RealtimeHeartbeatPolicy policy1010 = RealtimeHeartbeatPolicy(
  pingInterval: Duration(seconds: 10),
  pingTimeout: Duration(seconds: 10),
);

Duration ms(int value) => Duration(milliseconds: value);
Duration s(num value) => Duration(milliseconds: (value * 1000).round());

const available = NetworkAvailabilityChange.available;
const validated = NetworkAvailabilityChange.validated;
const lost = NetworkAvailabilityChange.lost;

const Err<RemoteSession?> http503 = Err<RemoteSession?>(
  ServerFailure(debugDetail: '503', statusCode: 503),
);

/// Prompt 47, end to end: `remote-session:active` arrives for the session
/// held in CONNECTING (screen shared, no command), the `/current` read it
/// causes fails, the socket stays up and nothing else happens. Before the fix
/// the tablet stayed CONNECTING — commands refused `session_not_active` —
/// until another cue. Every bloc and coordinator is the real one; the socket,
/// REST, the peer, the capture, the accessibility service and Android's
/// network callback are faked, and every deadline runs on one [ManualTimers].
void main() {
  late FakeDeviceRealtimeClient client;
  late FakeRemoteSessionRepository remoteSessionRepository;
  late FakeEndedRemoteSessionStore endedSessionStore;
  late FakeWebRtcPeerConnectionFactory peerFactory;
  late FakeScreenCaptureClient screenCapture;
  late FakeRemoteControlAccessibilityClient accessibility;
  late DeviceCredentialRevocation credentialRevocation;
  late ManualTimers timers;
  late HeartbeatWatchdog watchdog;
  late FakeNetworkAvailabilityMonitor network;
  late FakeDeviceAuthRepository authRepository;

  /// The tablet's clocks running ahead of its timers: an isolate that was
  /// blocked, or a device that slept (the wall clock part).
  late Duration clocksAhead;

  late DeviceSessionBloc sessionBloc;
  late DeviceRealtimeBloc realtimeBloc;
  late SupportBloc supportBloc;
  late RemoteSessionBloc remoteSessionBloc;
  late SignalingBloc signalingBloc;
  late WebRtcSessionBloc webRtcBloc;

  late List<Future<void> Function()> disposers;

  setUp(() {
    client = FakeDeviceRealtimeClient();
    final storage = FakeDeviceCredentialsStorage(testCredentials);
    final tokenStore = InMemoryDeviceTokenStore();
    authRepository = FakeDeviceAuthRepository(tokenStore: tokenStore);
    network = FakeNetworkAvailabilityMonitor();
    final supportRepository = FakeSupportRepository();
    remoteSessionRepository = FakeRemoteSessionRepository();
    endedSessionStore = FakeEndedRemoteSessionStore();
    peerFactory = FakeWebRtcPeerConnectionFactory();
    screenCapture = FakeScreenCaptureClient();
    accessibility = FakeRemoteControlAccessibilityClient();
    credentialRevocation = DeviceCredentialRevocation();
    timers = ManualTimers();
    clocksAhead = Duration.zero;
    watchdog = HeartbeatWatchdog(
      timerFactory: timers.factory,
      monotonicClock: () => timers.now + clocksAhead,
      wallClock: () => DateTime.utc(2026, 11, 26).add(timers.now + clocksAhead),
    );

    final loadDeviceCredentials = LoadDeviceCredentials(storage);
    final authenticateDevice = AuthenticateDevice(authRepository);

    sessionBloc = DeviceSessionBloc(
      loadDeviceCredentials: loadDeviceCredentials,
      authenticateDevice: authenticateDevice,
      checkDeviceStatus: CheckDeviceStatus(authRepository),
      suspendDeviceAuthorization: SuspendDeviceAuthorization(authRepository),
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
      clock: () => DateTime.utc(2026, 12, 7).add(timers.now),
      heartbeatWatchdog: watchdog,
      networkMonitor: network,
    );
    supportBloc = SupportBloc(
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
      endedSessionStore: endedSessionStore,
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

    disposers = [
      webRtcCoordinator.dispose,
      signalingCoordinator.dispose,
      remoteSessionCoordinator.dispose,
      supportCoordinator.dispose,
      realtimeCoordinator.dispose,
      credentialRevocation.dispose,
      webRtcBloc.close,
      signalingBloc.close,
      remoteSessionBloc.close,
      supportBloc.close,
      realtimeBloc.close,
      sessionBloc.close,
      network.close,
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

  Future<void> connectSocket() async {
    await client.emit(const RealtimeConnected(heartbeat: policy1010));
    await settle();
  }

  Future<bool> tapRuns(FakeWebRtcDataChannel channel, String id) async {
    final before = accessibility.taps.length;
    channel.pushTap(id);
    await settle();
    return accessibility.taps.length > before;
  }

  bool refusedAsNotActive(FakeWebRtcDataChannel channel, String id) =>
      channel.sentAcks.any(
        (ack) =>
            ack.id == id &&
            !ack.ok &&
            ack.error == RemoteControlError.sessionNotActive,
      );

  bool authorityConfirmed() {
    final state = remoteSessionBloc.state;
    return state is RemoteSessionLive &&
        state.authority == RemoteSessionAuthority.confirmed;
  }

  bool suspended() {
    final state = remoteSessionBloc.state;
    return state is RemoteSessionLive && state.isSuspended;
  }

  bool joined() => signalingBloc.state is SignalingJoined;

  /// Everything the suspension must have done, and everything it must have
  /// kept.
  void expectSuspendedAndKept(FakeWebRtcPeerConnection peer) {
    expect(suspended(), isTrue);
    expect(joined(), isFalse, reason: 'room left until confirmed');
    expect(screenCapture.transmitting, isFalse, reason: 'video held back');
    expect(screenCapture.isActive, isTrue, reason: 'MediaProjection kept');
    expect(screenCapture.stopCount, 0);
    expect(peer.isClosed, isFalse, reason: 'peer kept for the recovery');
    expect(remoteSessionRepository.closedIds, isEmpty);
  }

  /// The Wi-Fi goes: the socket is destroyed, the transport backs off, every
  /// attempt fails at once, and a re-read of the session leaves and fails.
  Future<void> wifiGone() async {
    client.phase = RealtimeTransportPhase.waiting;
    await client.emit(const RealtimeDisconnected());
    await network.report(lost);
    await client.emit(const RealtimeReconnectAttempt());
    await client.emit(const RealtimeConnectFailed());
    await settle();
  }

  /// The Wi-Fi is back: Android reports the network, the bloc opens a new
  /// socket. Returns the number of sockets opened so far.
  Future<int> wifiBack() async {
    await network.report(available);
    client.phase = RealtimeTransportPhase.attempting;
    await network.report(validated);
    return client.connectedWithTokens.length;
  }

  Future<void> socketAccepted() async {
    client.phase = RealtimeTransportPhase.connected;
    await connectSocket();
  }

  void expectNothingLeft(FakeWebRtcPeerConnection peer) {
    expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
    expect(joined(), isFalse);
    expect(screenCapture.transmitting, isFalse);
    expect(screenCapture.isActive, isFalse, reason: 'capture stopped');
    expect(peer.isClosed, isTrue);
  }


  /// One Engine.IO PING reaching the tablet now.
  Future<void> ping() async {
    await client.emit(const RealtimeHeartbeat());
    await settle();
  }

  /// [duration] passes with the backend's PINGs arriving every 10 s, so the
  /// heartbeat watchdog stays quiet.
  Future<void> elapseWithPings(Duration duration) async {
    var left = duration;
    while (left > Duration.zero) {
      final step = left > s(10) ? s(10) : left;
      await elapse(step);
      left -= step;
      await ping();
    }
  }

  /// Socket up, room joined, peer connected, control channel open, screen
  /// shared and transmitted, session CONNECTING and confirmed: no command
  /// runs yet.
  Future<(FakeWebRtcPeerConnection, FakeWebRtcDataChannel)>
  reachConnectingAssistance() async {
    remoteSessionRepository.currentResult = connectingRemoteSession;
    sessionBloc.add(const DeviceSessionStarted());
    await settle();
    realtimeBloc.add(const DeviceRealtimeStartRequested());
    await settle();
    await connectSocket();

    await client.deliver(offerReceived());
    await settle();
    final peer = peerFactory.last;
    peer.pushConnectionState(WebRtcConnectionState.connected);
    final channel = peer.pushDataChannel();
    await settle();
    channel.pushState(WebRtcDataChannelState.open);
    await settle();

    expect(remoteSessionBloc.state, isA<RemoteSessionConnecting>());
    expect(authorityConfirmed(), isTrue);
    expect(joined(), isTrue);
    expect(screenCapture.transmitting, isTrue);
    expect(screenCapture.dialogs, [testRemoteSessionId]);
    expect(accessibility.controlOpen, isFalse);
    expect(await tapRuns(channel, 'connecting'), isFalse);
    expect(refusedAsNotActive(channel, 'connecting'), isTrue);
    return (peer, channel);
  }

  /// The technician's `/activate` committed and its event reached the
  /// tablet; the read it causes answers [first].
  Future<void> activationWhoseReadAnswers(Result<RemoteSession?> first) async {
    remoteSessionRepository.currentResult = first;
    await client.emit(
      const RealtimeRemoteSessionActivated(testRemoteSessionId),
    );
    await settle();
  }

  /// Control was granted with everything the existing flow needs, nothing
  /// duplicated.
  Future<void> expectControlGranted(
    FakeWebRtcDataChannel channel,
    FakeWebRtcPeerConnection peer, {
    required int joins,
  }) async {
    expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
    expect(authorityConfirmed(), isTrue);
    expect(accessibility.controlOpen, isTrue);
    expect(await tapRuns(channel, 'granted'), isTrue);
    expect(screenCapture.dialogs, [testRemoteSessionId], reason: 'no 2nd');
    expect(screenCapture.stopCount, 0, reason: 'same capture');
    expect(screenCapture.transmitting, isTrue);
    expect(peer.isClosed, isFalse);
    expect(peerFactory.created, hasLength(1), reason: 'same peer');
    expect(client.joinedSessionIds, hasLength(joins), reason: 'no new join');
  }

  group('the activation read fails, the socket stays up', () {
    test('1, 14. 503, no other event: CONNECTING (video, no command) until '
        'the re-read 2 s later confirms ACTIVE; then control on the same '
        'capture, peer and room', () async {
      final (peer, channel) = await reachConnectingAssistance();
      final joins = client.joinedSessionIds.length;

      await activationWhoseReadAnswers(http503);
      expect(remoteSessionBloc.state, isA<RemoteSessionConnecting>());
      expect(accessibility.controlOpen, isFalse);
      expect(await tapRuns(channel, 'after 503'), isFalse);
      expect(refusedAsNotActive(channel, 'after 503'), isTrue);
      expect(screenCapture.transmitting, isTrue, reason: 'CONNECTING shares');

      remoteSessionRepository.currentResult = activatedRemoteSession;
      await elapse(s(1.9));
      expect(accessibility.controlOpen, isFalse);
      await elapse(s(0.1));
      await expectControlGranted(channel, peer, joins: joins);
    });

    test('4. timeout (a read held 10 s, then failed): the next read leaves at '
        '6 s and confirms', () async {
      final (peer, channel) = await reachConnectingAssistance();
      final joins = client.joinedSessionIds.length;
      remoteSessionRepository.holdReads = true;
      await activationWhoseReadAnswers(activatedRemoteSession);
      expect(remoteSessionRepository.heldReads, hasLength(1));

      await elapse(s(6));
      expect(remoteSessionRepository.heldReads, hasLength(2));
      expect(accessibility.controlOpen, isFalse);
      await ping();

      // The first read's connect timeout ends it at 10 s.
      await elapse(s(4));
      remoteSessionRepository.heldReads[0].complete(
        const Err<RemoteSession?>(NetworkFailure(debugDetail: 'timeout')),
      );
      await settle();
      expect(accessibility.controlOpen, isFalse);

      remoteSessionRepository.heldReads[1].complete(activatedRemoteSession);
      await settle();
      await expectControlGranted(channel, peer, joins: joins);
    });

    test('2. two errors, then ACTIVE: control at the third read', () async {
      final (peer, channel) = await reachConnectingAssistance();
      final joins = client.joinedSessionIds.length;
      remoteSessionRepository.currentQueue.addAll([http503, http503]);
      await activationWhoseReadAnswers(activatedRemoteSession);
      await elapse(s(2));
      expect(accessibility.controlOpen, isFalse);
      await elapse(s(4));
      await expectControlGranted(channel, peer, joins: joins);
    });

    test('12. 401 that survives the renewal: not repeated, no control',
        () async {
      final (_, channel) = await reachConnectingAssistance();
      await activationWhoseReadAnswers(
        const Err<RemoteSession?>(AuthFailure(debugDetail: '401')),
      );
      final reads = remoteSessionRepository.currentCount;
      await elapseWithPings(s(60));
      expect(remoteSessionRepository.currentCount, reads);
      expect(accessibility.controlOpen, isFalse);
      expect(await tapRuns(channel, 'after 401'), isFalse);
    });
  });

  group('what ends the re-reads', () {
    test('8. FINALIZAR during the retries: everything torn down at once, '
        'one close, no re-read, a late ACTIVE reopens nothing', () async {
      final (peer, channel) = await reachConnectingAssistance();
      remoteSessionRepository.holdReads = true;
      await activationWhoseReadAnswers(activatedRemoteSession);
      remoteSessionRepository.heldReads[0].complete(http503);
      await settle();

      remoteSessionBloc.add(const RemoteSessionCloseRequested());
      await settle();
      expect(remoteSessionRepository.closedIds, [testRemoteSessionId]);
      expect(screenCapture.isActive, isFalse);
      expect(screenCapture.transmitting, isFalse);
      expect(peer.isClosed, isTrue);
      expect(accessibility.controlOpen, isFalse);
      expect(await tapRuns(channel, 'finalizar'), isFalse);

      final reads = remoteSessionRepository.heldReads.length;
      await elapseWithPings(s(30));
      expect(remoteSessionRepository.heldReads, hasLength(reads));
      for (final read in remoteSessionRepository.heldReads) {
        if (!read.isCompleted) read.complete(activatedRemoteSession);
      }
      await settle();
      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
      expect(accessibility.openedGrants, isEmpty);
    });

    test('9. SYSTEM during the retries: withdrawn at once; the re-read on the '
        'wire answering ACTIVE grants nothing', () async {
      final (peer, _) = await reachConnectingAssistance();
      remoteSessionRepository.holdReads = true;
      await activationWhoseReadAnswers(activatedRemoteSession);
      remoteSessionRepository.heldReads[0].complete(http503);
      await settle();
      await elapse(s(2));
      expect(remoteSessionRepository.heldReads, hasLength(2));

      await client.emit(
        const RealtimeRemoteSessionClosed(
          testRemoteSessionId,
          endedBy: 'SYSTEM',
        ),
      );
      await settle();
      expect(remoteSessionBloc.state, isA<RemoteSessionClosedRemotely>());
      expectNothingLeft(peer);

      remoteSessionRepository.heldReads[1].complete(activatedRemoteSession);
      await settle();
      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
      expect(accessibility.openedGrants, isEmpty);
      expect(screenCapture.isActive, isFalse);
    });
  });

  group('with the reconnection of Prompt 46', () {
    test('7, G. the Wi-Fi goes during the retries: suspended; after the '
        'return the read confirms ACTIVE on the same capture', () async {
      final (peer, channel) = await reachConnectingAssistance();
      await activationWhoseReadAnswers(http503);

      await elapse(s(1));
      await wifiGone();
      expectSuspendedAndKept(peer);
      await elapse(s(5));
      await wifiBack();
      remoteSessionRepository.currentResult = activatedRemoteSession;
      await socketAccepted();

      expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
      expect(authorityConfirmed(), isTrue);
      expect(joined(), isTrue);
      expect(accessibility.controlOpen, isTrue);
      expect(await tapRuns(channel, 'after return'), isTrue);
      expect(screenCapture.dialogs, [testRemoteSessionId]);
      expect(screenCapture.stopCount, 0);
    });
  });

  group('a new assistance', () {
    test('11, I. after a SYSTEM close: created whose read fails, re-read, '
        'consent for the new capture, activation that fails once, control',
        () async {
      final (peer, _) = await reachConnectingAssistance();
      remoteSessionRepository.currentResult = noRemoteSession;
      await client.emit(
        const RealtimeRemoteSessionClosed(
          testRemoteSessionId,
          endedBy: 'SYSTEM',
        ),
      );
      await settle();
      expectNothingLeft(peer);
      expect(remoteSessionBloc.state, isA<RemoteSessionIdle>());

      const next = RemoteSession(
        id: testOtherRemoteSessionId,
        supportRequestId: testSupportRequestId,
        status: RemoteSessionStatus.connecting,
        technician: testRemoteSessionTechnician,
      );
      remoteSessionRepository.currentResult = http503;
      await client.emit(
        const RealtimeRemoteSessionCreated(
          remoteSessionId: testOtherRemoteSessionId,
          supportRequestId: testSupportRequestId,
          technicianId: testTechnicianId,
        ),
      );
      await settle();
      expect(remoteSessionBloc.state, isA<RemoteSessionIdle>());

      remoteSessionRepository.currentResult = const Ok<RemoteSession?>(next);
      await elapse(s(2));
      expect(remoteSessionBloc.state, isA<RemoteSessionConnecting>());
      expect(joined(), isTrue);
      expect(client.joinedSessionIds.last, testOtherRemoteSessionId);

      await client.deliver(
        offerReceived(remoteSessionId: testOtherRemoteSessionId),
      );
      await settle();
      final peer2 = peerFactory.last;
      peer2.pushConnectionState(WebRtcConnectionState.connected);
      final channel2 = peer2.pushDataChannel();
      await settle();
      channel2.pushState(WebRtcDataChannelState.open);
      await settle();
      expect(screenCapture.dialogs, [
        testRemoteSessionId,
        testOtherRemoteSessionId,
      ]);

      remoteSessionRepository.currentResult = http503;
      await client.emit(
        const RealtimeRemoteSessionActivated(testOtherRemoteSessionId),
      );
      await settle();
      expect(accessibility.controlOpen, isFalse);
      remoteSessionRepository.currentResult = Ok<RemoteSession?>(
        RemoteSession(
          id: testOtherRemoteSessionId,
          supportRequestId: testSupportRequestId,
          status: RemoteSessionStatus.active,
          connectedAt: DateTime.utc(2026, 12, 7),
          technician: testRemoteSessionTechnician,
        ),
      );
      await elapse(s(2));
      expect(authorityConfirmed(), isTrue);
      expect(accessibility.controlOpen, isTrue);
      expect(await tapRuns(channel2, 'second assistance'), isTrue);
    });

    test('the identity revoked during the retries: everything dropped, no '
        'read after', () async {
      final (peer, _) = await reachConnectingAssistance();
      await activationWhoseReadAnswers(http503);
      credentialRevocation.report();
      await settle();
      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
      final reads = remoteSessionRepository.currentCount;
      await elapse(s(60));
      expect(remoteSessionRepository.currentCount, reads);
      expect(peer.isClosed, isTrue);
      expect(accessibility.controlOpen, isFalse);
    });
  });
}
