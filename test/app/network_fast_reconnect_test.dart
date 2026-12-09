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
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_ended_by.dart';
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

/// Prompt 46, end to end: the network coming back starts the reconnection at
/// once (R1), a read left on the wire no longer holds the authority back
/// (R2), and nothing about either grants anything. Every bloc and coordinator
/// is the real one; the socket, REST, the peer, the capture, the
/// accessibility service and Android's network callback are faked, and every
/// deadline runs on one [ManualTimers].
///
/// A Wi-Fi cut, as the T10A shows it: Android destroys the socket at once
/// ([RealtimeDisconnected]), the transport retries on its backoff with every
/// attempt failing immediately, and the network callback reports `lost`, then
/// `available` and `validated` when the Wi-Fi is back.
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

  /// Socket up with the backend's 10/10, room joined, peer connected, control
  /// channel open, screen shared and transmitted, session ACTIVE. No time has
  /// passed: the watchdog's first deadline is 13 s ahead.
  Future<(FakeWebRtcPeerConnection, FakeWebRtcDataChannel)>
  reachActiveAssistance() async {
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

    remoteSessionRepository.currentResult = activatedRemoteSession;
    await client.emit(
      const RealtimeRemoteSessionActivated(testRemoteSessionId),
    );
    await settle();

    expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
    expect(authorityConfirmed(), isTrue);
    expect(joined(), isTrue);
    expect(screenCapture.transmitting, isTrue);
    expect(await tapRuns(channel, 'before'), isTrue);
    return (peer, channel);
  }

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

  group('R1: the reconnection starts when the Wi-Fi is back', () {
    test('1-5, 8-9, 23-28. cut, return: a new socket at once; nothing is '
        'granted until the REST read after the handshake confirms ACTIVE; '
        'then the room, the same capture and control come back', () async {
      final (peer, channel) = await reachActiveAssistance();
      final sockets = client.connectedWithTokens.length;

      await wifiGone();
      expectSuspendedAndKept(peer);
      expect(await tapRuns(channel, 'during the cut'), isFalse);
      expect(refusedAsNotActive(channel, 'during the cut'), isTrue);
      expect(client.connectedWithTokens, hasLength(sockets));

      await elapse(s(5));
      expect(await wifiBack(), sockets + 1, reason: 'one new socket, at once');
      // Network back, socket on its way: still nothing.
      expectSuspendedAndKept(peer);
      expect(await tapRuns(channel, 'network back'), isFalse);

      remoteSessionRepository.holdReads = true;
      await socketAccepted();
      // The handshake is accepted: still nothing until REST answers.
      expect(suspended(), isTrue);
      expect(joined(), isFalse);
      expect(screenCapture.transmitting, isFalse);
      expect(await tapRuns(channel, 'socket back'), isFalse);

      remoteSessionRepository.heldReads.last.complete(activatedRemoteSession);
      await settle();
      expect(authorityConfirmed(), isTrue);
      expect(joined(), isTrue);
      expect(client.joinedSessionIds.last, testRemoteSessionId);
      expect(screenCapture.transmitting, isTrue);
      expect(screenCapture.dialogs, [testRemoteSessionId], reason: 'no dialog');
      expect(await tapRuns(channel, 'confirmed'), isTrue);
    });

    test('24. the web\'s recovery offer is answered with the same capture',
        () async {
      final (peer, _) = await reachActiveAssistance();
      await wifiGone();
      peer.pushConnectionState(WebRtcConnectionState.failed);
      await settle();
      await wifiBack();
      remoteSessionRepository.currentResult = activatedRemoteSession;
      await socketAccepted();
      expect(authorityConfirmed(), isTrue);

      await client.deliver(offerReceived(sdp: testSecondOfferSdp));
      await settle();
      final recovered = peerFactory.last;
      expect(recovered, isNot(same(peer)));
      recovered.pushConnectionState(WebRtcConnectionState.connected);
      final channel = recovered.pushDataChannel();
      await settle();
      channel.pushState(WebRtcDataChannelState.open);
      await settle();

      expect(screenCapture.dialogs, [testRemoteSessionId], reason: 'reused');
      expect(screenCapture.transmitting, isTrue);
      expect(await tapRuns(channel, 'recovered'), isTrue);
    });

    test('6-7. the Wi-Fi comes back but the backend is unreachable: one '
        'attempt, then the transport backs off; the session stays suspended '
        'and is still ended by the grace', () async {
      final (peer, channel) = await reachActiveAssistance();
      await wifiGone();
      final sockets = await wifiBack();

      client.phase = RealtimeTransportPhase.waiting;
      // `validated` arrived while the attempt made for `available` was on its
      // way: its failure starts one more at once. Two events, two attempts.
      await client.emit(const RealtimeConnectFailed());
      expect(client.connectedWithTokens, hasLength(sockets + 1));
      // After that, the transport's backoff alone.
      await client.emit(const RealtimeConnectFailed());
      await client.emit(const RealtimeConnectFailed());
      expect(client.connectedWithTokens, hasLength(sockets + 1));
      expectSuspendedAndKept(peer);
      expect(await tapRuns(channel, 'unreachable'), isFalse);

      await elapse(RemoteSessionBloc.defaultAuthorityGracePeriod);
      expect(remoteSessionBloc.state, isA<RemoteSessionEndedLocally>());
      expect(remoteSessionRepository.closedIds, isEmpty, reason: 'no DEVICE close');
    });

    test('20-22. two cuts in a row: one new socket per return, one join per '
        'confirmation, no duplicate', () async {
      final (peer, _) = await reachActiveAssistance();
      final sockets = client.connectedWithTokens.length;
      final joins = client.joinedSessionIds.length;
      remoteSessionRepository.holdReads = true;

      await wifiGone();
      await wifiBack();
      await socketAccepted();
      // The first return's read is still on the wire when the Wi-Fi goes
      // again.
      final firstRead = remoteSessionRepository.heldReads.last;
      await elapse(s(1));
      await wifiGone();
      await elapse(s(3));
      await wifiBack();
      await socketAccepted();
      expect(client.connectedWithTokens, hasLength(sockets + 2));

      // The first return's read answers ACTIVE late: it grants nothing.
      firstRead.complete(activatedRemoteSession);
      await settle();
      expect(suspended(), isTrue);
      expect(client.joinedSessionIds, hasLength(joins));

      remoteSessionRepository.heldReads.last.complete(activatedRemoteSession);
      await settle();
      expect(authorityConfirmed(), isTrue);
      expect(client.joinedSessionIds, hasLength(joins + 1));
      expect(peer.isClosed, isFalse);
    });

    test('12. heartbeat overdue on a socket that rode the old network: the '
        'network event replaces it at once', () async {
      final (peer, _) = await reachActiveAssistance();
      final sockets = client.connectedWithTokens.length;
      await elapse(s(13));
      expect(realtimeBloc.state, isA<DeviceRealtimeHeartbeatOverdue>());
      expectSuspendedAndKept(peer);

      await network.report(available);
      expect(client.connectedWithTokens, hasLength(sockets + 1));
      expect(suspended(), isTrue);

      remoteSessionRepository.currentResult = activatedRemoteSession;
      await socketAccepted();
      expect(authorityConfirmed(), isTrue);
      expect(screenCapture.transmitting, isTrue);
    });
  });

  group('R2: a read left on the wire by the cut', () {
    test('13-19. the reconnection read gets a 503, the read from the cut '
        'still hangs: the next re-read goes out on the backoff and confirms; '
        'the hung read\'s late ACTIVE changes nothing', () async {
      final (peer, channel) = await reachActiveAssistance();
      remoteSessionRepository.holdReads = true;
      await wifiGone();
      await elapse(s(2)); // the re-read that will hang
      final hung = remoteSessionRepository.heldReads.last;

      await wifiBack();
      await socketAccepted();
      remoteSessionRepository.heldReads.last.complete(
        const Err<RemoteSession?>(ServerFailure()),
      );
      await settle();
      expectSuspendedAndKept(peer);

      final reads = remoteSessionRepository.heldReads.length;
      await elapse(s(2));
      expect(remoteSessionRepository.heldReads, hasLength(reads + 1));
      remoteSessionRepository.heldReads.last.complete(activatedRemoteSession);
      await settle();
      expect(authorityConfirmed(), isTrue);
      expect(await tapRuns(channel, 'confirmed'), isTrue);

      hung.complete(activatedRemoteSession);
      await settle();
      expect(authorityConfirmed(), isTrue);
    });

    test('16-17. the hung read answers that the session is gone (null or '
        'CLOSED): it is withdrawn, however late', () async {
      final (peer, _) = await reachActiveAssistance();
      remoteSessionRepository.holdReads = true;
      await wifiGone();
      await elapse(s(2));
      final hung = remoteSessionRepository.heldReads.last;
      await wifiBack();
      await socketAccepted();
      remoteSessionRepository.heldReads.last.complete(
        const Err<RemoteSession?>(NetworkFailure()),
      );
      await settle();

      hung.complete(
        Ok<RemoteSession?>(closedSessionBy(RemoteSessionEndedBy.system)),
      );
      await settle();
      expectNothingLeft(peer);
    });
  });

  group('what the recovery must never bring back', () {
    test('29. FINALIZAR while the network is back but nothing is confirmed: '
        'ended for good; the later ACTIVE answer does not reopen it', () async {
      final (peer, channel) = await reachActiveAssistance();
      await wifiGone();
      await wifiBack();
      remoteSessionRepository.holdReads = true;
      await socketAccepted();

      remoteSessionBloc.add(const RemoteSessionCloseRequested());
      await settle();
      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));

      // The reconnection's read answers ACTIVE after the press.
      for (final read in remoteSessionRepository.heldReads) {
        if (!read.isCompleted) read.complete(activatedRemoteSession);
      }
      await settle();
      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
      expect(joined(), isFalse);
      expect(screenCapture.transmitting, isFalse);
      expect(screenCapture.isActive, isFalse);
      expect(peer.isClosed, isTrue);
      expect(await tapRuns(channel, 'after FINALIZAR'), isFalse);
      expect(remoteSessionRepository.closedIds, contains(testRemoteSessionId));
    });

    test('30. the backend closed it as SYSTEM during the cut: the first read '
        'after the return ends it; nothing is joined or transmitted', () async {
      final (peer, channel) = await reachActiveAssistance();
      await wifiGone();
      await elapse(s(25));
      remoteSessionRepository.currentResult = noRemoteSession;
      await wifiBack();
      await socketAccepted();

      expectNothingLeft(peer);
      expect(remoteSessionBloc.state, const RemoteSessionIdle(interrupted: true));
      expect(await tapRuns(channel, 'after SYSTEM'), isFalse);
      expect(remoteSessionRepository.closedIds, isEmpty);
    });

    test('30b. remote-session:closed (SYSTEM) right after the return, before '
        'REST answers: withdrawn at once and never recovered', () async {
      final (peer, _) = await reachActiveAssistance();
      await wifiGone();
      await wifiBack();
      remoteSessionRepository.holdReads = true;
      await socketAccepted();

      await client.emit(
        const RealtimeRemoteSessionClosed(
          testRemoteSessionId,
          endedBy: 'SYSTEM',
        ),
      );
      await settle();
      for (final read in remoteSessionRepository.heldReads) {
        if (!read.isCompleted) read.complete(activatedRemoteSession);
      }
      await settle();
      expectNothingLeft(peer);
    });

    test('31. the device was revoked during the cut: the new socket is '
        'refused, the login is refused, everything is taken down', () async {
      final (peer, _) = await reachActiveAssistance();
      await wifiGone();
      authRepository.loginResult = const Err(CredentialRejectedFailure());
      await wifiBack();

      await client.emit(const RealtimeHandshakeRejected());
      await settle();
      expect(sessionBloc.state, isA<DeviceSessionCredentialRefused>());
      expect(realtimeBloc.state, isA<DeviceRealtimeDisconnected>());
      expectNothingLeft(peer);

      // Network events after that open nothing.
      final sockets = client.connectedWithTokens.length;
      await network.report(available);
      expect(client.connectedWithTokens, hasLength(sockets));
    });

    test('32. a new assistance after a SYSTEM close goes through its own '
        'consent and its own confirmation', () async {
      final (peer, _) = await reachActiveAssistance();
      await wifiGone();
      remoteSessionRepository.currentResult = noRemoteSession;
      await wifiBack();
      await socketAccepted();
      expectNothingLeft(peer);

      remoteSessionRepository.currentResult = const Ok<RemoteSession?>(
        RemoteSession(
          id: testOtherRemoteSessionId,
          supportRequestId: testSupportRequestId,
          status: RemoteSessionStatus.active,
          technician: testRemoteSessionTechnician,
        ),
      );
      await client.emit(
        const RealtimeRemoteSessionCreated(
          remoteSessionId: testOtherRemoteSessionId,
          supportRequestId: testSupportRequestId,
          technicianId: testTechnicianId,
        ),
      );
      await settle();
      await client.deliver(
        offerReceived(remoteSessionId: testOtherRemoteSessionId),
      );
      await settle();
      final newPeer = peerFactory.last;
      newPeer.pushConnectionState(WebRtcConnectionState.connected);
      final channel = newPeer.pushDataChannel();
      await settle();
      channel.pushState(WebRtcDataChannelState.open);
      await settle();

      expect(screenCapture.dialogs, [
        testRemoteSessionId,
        testOtherRemoteSessionId,
      ]);
      expect(await tapRuns(channel, 'new assistance'), isTrue);
    });

    test('33. after a restart, a network event and a reconnection do not '
        'resume a session an earlier run held', () async {
      endedSessionStore.held = testRemoteSessionId;
      remoteSessionRepository.currentResult = activatedRemoteSession;
      sessionBloc.add(const DeviceSessionStarted());
      await settle();
      realtimeBloc.add(const DeviceRealtimeStartRequested());
      await settle();
      client.phase = RealtimeTransportPhase.waiting;
      await client.emit(const RealtimeConnectFailed());
      await network.report(available);
      await socketAccepted();

      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
      expect(joined(), isFalse);
      expect(screenCapture.dialogs, isEmpty);
    });
  });
}
