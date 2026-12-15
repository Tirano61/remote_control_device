import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/remote_session_coordinator.dart';
import 'package:remote_control_device/app/signaling_coordinator.dart';
import 'package:remote_control_device/app/support_coordinator.dart';
import 'package:remote_control_device/app/webrtc_coordinator.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/check_device_status.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/domain/usecases/suspend_device_authorization.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';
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
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_connection_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_data_channel_state.dart';
import 'package:remote_control_device/features/webrtc/domain/remote_session_ice_configurations.dart';
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';

import '../fakes/device_fakes.dart';
import '../fakes/ice_fakes.dart';
import '../fakes/manual_timers.dart';
import '../fakes/realtime_fakes.dart';
import '../fakes/remote_control_fakes.dart';
import '../fakes/remote_session_fakes.dart';
import '../fakes/screen_capture_fakes.dart';
import '../fakes/signaling_fakes.dart';
import '../fakes/support_fakes.dart';
import '../fakes/webrtc_fakes.dart';

/// The ICE configuration inside a whole assistance: every bloc, coordinator and
/// the configuration source itself are the real ones. The socket, REST, the
/// peer connection and the capture are faked, and every deadline runs on one
/// [ManualTimers].
void main() {
  const offerB = testSecondOfferSdp;
  const offerC = 'v=0\r\no=- 55555 2 IN IP4 127.0.0.1\r\n';

  late FakeDeviceRealtimeClient client;
  late FakeRemoteSessionRepository sessions;
  late FakeIceConfigurationRepository ice;
  late FakeWebRtcPeerConnectionFactory peers;
  late FakeScreenCaptureClient capture;
  late FakeRemoteControlAccessibilityClient accessibility;
  late InMemoryDeviceTokenStore tokenStore;
  late DeviceCredentialRevocation revocation;
  late ManualTimers timers;

  late DeviceSessionBloc sessionBloc;
  late DeviceRealtimeBloc realtimeBloc;
  late RemoteSessionBloc remoteSessionBloc;
  late SignalingBloc signalingBloc;
  late WebRtcSessionBloc webRtcBloc;
  late List<Future<void> Function()> disposers;

  setUp(() {
    client = FakeDeviceRealtimeClient();
    sessions = FakeRemoteSessionRepository();
    ice = FakeIceConfigurationRepository([issuedTurn()]);
    peers = FakeWebRtcPeerConnectionFactory();
    capture = FakeScreenCaptureClient();
    accessibility = FakeRemoteControlAccessibilityClient();
    tokenStore = InMemoryDeviceTokenStore();
    revocation = DeviceCredentialRevocation();
    timers = ManualTimers();
    final supportRepository = FakeSupportRepository();
    final authRepository = FakeDeviceAuthRepository(tokenStore: tokenStore);
    final loadDeviceCredentials = LoadDeviceCredentials(
      FakeDeviceCredentialsStorage(testCredentials),
    );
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
    );
    final supportBloc = SupportBloc(
      requestSupport: RequestSupport(supportRepository),
      loadCurrentSupportRequest: LoadCurrentSupportRequest(supportRepository),
      acceptSupportRequest: AcceptSupportRequest(supportRepository),
      rejectSupportRequest: RejectSupportRequest(supportRepository),
      cancelSupportRequest: CancelSupportRequest(supportRepository),
    );
    remoteSessionBloc = RemoteSessionBloc(
      loadCurrentRemoteSession: LoadCurrentRemoteSession(sessions),
      closeRemoteSession: CloseRemoteSession(sessions),
      endedSessionStore: FakeEndedRemoteSessionStore(),
      timerFactory: timers.factory,
    );
    signalingBloc = SignalingBloc(client: client);
    webRtcBloc = WebRtcSessionBloc(
      peerConnectionFactory: peers,
      signaling: signalingBloc,
      iceConfigurations: RemoteSessionIceConfigurations(
        repository: ice,
        tokenStore: tokenStore,
        elapsed: () => timers.now,
        timerFactory: timers.factory,
      ),
      screenCapture: capture,
      remoteControl: accessibility,
      timerFactory: timers.factory,
    );

    final coordinators = [
      (DeviceRealtimeCoordinator(
        sessionBloc: sessionBloc,
        realtimeBloc: realtimeBloc,
        credentialRevocation: revocation,
      )..start()).dispose,
      (SupportCoordinator(
        realtimeClient: client,
        realtimeBloc: realtimeBloc,
        sessionBloc: sessionBloc,
        supportBloc: supportBloc,
      )..start()).dispose,
      (RemoteSessionCoordinator(
        realtimeClient: client,
        realtimeBloc: realtimeBloc,
        sessionBloc: sessionBloc,
        supportBloc: supportBloc,
        remoteSessionBloc: remoteSessionBloc,
      )..start()).dispose,
      (SignalingCoordinator(
        realtimeBloc: realtimeBloc,
        remoteSessionBloc: remoteSessionBloc,
        signalingBloc: signalingBloc,
      )..start()).dispose,
      (WebRtcCoordinator(
        signalingBloc: signalingBloc,
        remoteSessionBloc: remoteSessionBloc,
        webRtcBloc: webRtcBloc,
      )..start()).dispose,
    ];
    disposers = [
      ...coordinators.reversed,
      revocation.dispose,
      webRtcBloc.close,
      signalingBloc.close,
      remoteSessionBloc.close,
      supportBloc.close,
      realtimeBloc.close,
      sessionBloc.close,
    ];
  });

  tearDown(() async {
    for (final dispose in disposers) {
      await dispose();
    }
  });

  Future<void> settle() async {
    for (var i = 0; i < 24; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> elapse(Duration duration) async {
    timers.elapse(duration);
    await settle();
  }

  Future<void> offer([String sdp = testSdp]) async {
    await client.deliver(offerReceived(sdp: sdp));
    await settle();
  }

  bool confirmed() {
    final state = remoteSessionBloc.state;
    return state is RemoteSessionLive &&
        state.authority == RemoteSessionAuthority.confirmed;
  }

  Future<void> reachJoined() async {
    sessions.currentResult = connectingRemoteSession;
    sessionBloc.add(const DeviceSessionStarted());
    await settle();
    realtimeBloc.add(const DeviceRealtimeStartRequested());
    await settle();
    await client.emit(const RealtimeConnected());
    await settle();
    expect(signalingBloc.state, isA<SignalingJoined>());
  }

  Future<(FakeWebRtcPeerConnection, FakeWebRtcDataChannel)>
  reachActive() async {
    await reachJoined();
    await offer();
    final peer = peers.last;
    peer.pushConnectionState(WebRtcConnectionState.connected);
    final channel = peer.pushDataChannel();
    await settle();
    channel.pushState(WebRtcDataChannelState.open);
    sessions.currentResult = activatedRemoteSession;
    await client.emit(
      const RealtimeRemoteSessionActivated(testRemoteSessionId),
    );
    await settle();
    expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
    channel.pushTap('before');
    await settle();
    expect(accessibility.taps, hasLength(1));
    return (peer, channel);
  }

  Future<void> wifiGone() async {
    await client.emit(const RealtimeDisconnected());
    await settle();
  }

  Future<void> wifiBack() async {
    await client.emit(const RealtimeConnected());
    await settle();
  }

  test('an assistance asks once, however long it lasts', () async {
    final (peer, channel) = await reachActive();

    await elapse(const Duration(minutes: 90));

    expect(ice.requests, hasLength(1));
    expect(peers.configurations, [turnConfiguration()]);
    expect(peer.isClosed, isFalse);
    channel.pushTap('after the credentials expired');
    await settle();
    expect(accessibility.taps, hasLength(2));
  });

  test(
    'a recovery waits for the authority before asking for servers',
    () async {
      await reachActive();
      sessions.holdReads = true;
      await wifiGone();
      await wifiBack();
      // Back on the network, the session still to be confirmed over REST.
      expect(confirmed(), isFalse);
      await offer(offerB);
      expect(ice.requests, hasLength(1));
      expect(peers.createCount, 1);

      for (final read in sessions.heldReads) {
        if (!read.isCompleted) read.complete(activatedRemoteSession);
      }
      await settle();
      expect(confirmed(), isTrue);
      await offer(offerC);
      expect(ice.requests, hasLength(2));
      expect(peers.createCount, 2);
    },
  );

  test('90 minutes later the recovery is built with new credentials', () async {
    ice.answers = [
      issuedTurn(credential: 'old'),
      issuedTurn(credential: 'renewed'),
    ];
    final (first, _) = await reachActive();
    await elapse(const Duration(minutes: 90));
    await wifiGone();
    await wifiBack();
    await offer(offerB);

    expect(peers.configurations.last, turnConfiguration('renewed'));
    expect(first.isClosed, isTrue);
    // The same capture, with no new question to the user.
    expect(capture.dialogs, hasLength(1));
    expect(peers.last.attachedScreenTracks, hasLength(1));
  });

  test(
    'with the backend silent, valid credentials carry the recovery',
    () async {
      await reachActive();
      await elapse(const Duration(minutes: 20));
      await wifiGone();
      await wifiBack();
      ice.answers = [const IceConfigurationUnavailable()];
      await offer(offerB);
      await elapse(const Duration(milliseconds: 500));

      expect(peers.createCount, 2);
      expect(peers.configurations.last, turnConfiguration());
      expect(client.sentAnswers, hasLength(2));
    },
  );

  test('with expired ones it waits for the next offer instead', () async {
    await reachActive();
    await elapse(const Duration(minutes: 61));
    await wifiGone();
    await wifiBack();
    ice.answers = [const IceConfigurationUnavailable()];
    await offer(offerB);
    for (var i = 0; i < 10; i++) {
      await elapse(const Duration(seconds: 1));
    }
    expect(peers.createCount, 1);
    expect(client.sentAnswers, hasLength(1));
    expect(webRtcBloc.state, isA<WebRtcFailed>());
    expect(confirmed(), isTrue, reason: 'the assistance goes on');
    expect(capture.stopCount, 0);

    ice.answers = [issuedTurn(credential: 'renewed')];
    await offer(offerC);
    expect(peers.configurations.last, turnConfiguration('renewed'));
    expect(client.sentAnswers, hasLength(2));
  });

  test(
    '25. a 409 makes the tablet read the session, and that ends it',
    () async {
      await reachActive();
      final reads = sessions.currentCount;
      // Closed at the backend, and the event about it never arrived.
      sessions.currentResult = noRemoteSession;
      ice.answers = [
        const IceConfigurationRefused(IceConfigurationRefusal.sessionClosed),
      ];
      await offer(offerB);

      expect(sessions.currentCount, reads + 1);
      expect(remoteSessionBloc.state, isNot(isA<RemoteSessionLive>()));
      expect(webRtcBloc.state, isA<WebRtcIdle>());
      expect(peers.createCount, 1);
      expect(peers.last.isClosed, isTrue);
      expect(capture.stopCount, 1);
      expect(sessions.closedIds, isEmpty, reason: 'there is nothing to close');
    },
  );

  test('24. a 404 with the session still live connects nothing', () async {
    await reachActive();
    final reads = sessions.currentCount;
    ice.answers = [
      const IceConfigurationRefused(IceConfigurationRefusal.notFound),
    ];
    await offer(offerB);

    expect(sessions.currentCount, reads + 1);
    expect(confirmed(), isTrue);
    expect(peers.createCount, 1);
    expect(client.sentAnswers, hasLength(1));
    // One offer, one request, one read: nothing repeats by itself.
    await elapse(const Duration(seconds: 30));
    expect(ice.requests, hasLength(2));
    expect(sessions.currentCount, reads + 1);
  });

  test('FINALIZAR does not wait for the servers', () async {
    await reachJoined();
    ice.hold = true;
    await offer();
    expect(peers.createCount, 0);

    remoteSessionBloc.add(const RemoteSessionCloseRequested());
    await settle();
    expect(sessions.closedIds, [testRemoteSessionId]);
    expect(ice.requests.single.isAbandoned, isTrue);
    expect(webRtcBloc.state, isA<WebRtcIdle>());

    // They arrive after all.
    ice.requests.single.answer(issuedTurn());
    await settle();
    expect(peers.createCount, 0);
    expect(client.sentAnswers, isEmpty);
    expect(webRtcBloc.state, isA<WebRtcIdle>());
  });

  test('37. a credential revoked meanwhile leaves nothing behind', () async {
    await reachJoined();
    ice.hold = true;
    await offer();

    revocation.report();
    await settle();
    expect(tokenStore.hasToken, isFalse);

    ice.requests.single.answer(issuedTurn());
    await settle();
    expect(peers.createCount, 0);
    expect(client.sentAnswers, isEmpty);
    expect(capture.requests, isEmpty);
    expect(webRtcBloc.state, isA<WebRtcIdle>());
  });

  test('30–31. the Wi-Fi going away mid-request abandons it', () async {
    await reachJoined();
    ice.hold = true;
    await offer();
    await wifiGone();
    expect(ice.requests.single.isAbandoned, isTrue);

    ice.hold = false;
    await wifiBack();
    await offer(offerB);
    expect(peers.createCount, 1);
    expect(client.sentAnswers, hasLength(1));
  });

  test('the session is read while the servers are being asked for', () async {
    await reachJoined();
    ice.hold = true;
    await offer();
    sessions.currentResult = activatedRemoteSession;
    await client.emit(
      const RealtimeRemoteSessionActivated(testRemoteSessionId),
    );
    await settle();

    expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
    expect(confirmed(), isTrue);
    expect(peers.createCount, 0);
  });
}
