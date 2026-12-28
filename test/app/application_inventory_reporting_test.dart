import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/application_inventory_coordinator.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/remote_session_coordinator.dart';
import 'package:remote_control_device/app/signaling_coordinator.dart';
import 'package:remote_control_device/app/support_coordinator.dart';
import 'package:remote_control_device/app/webrtc_coordinator.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/application_inventory/domain/application_inventory_reporter.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';
import 'package:remote_control_device/features/device/domain/entities/device_credentials.dart';
import 'package:remote_control_device/features/device/domain/entities/device_session.dart';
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
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';

import '../fakes/application_inventory_fakes.dart';
import '../fakes/device_fakes.dart';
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

/// The inventory reported by the real reporter and coordinator alongside every
/// real bloc and coordinator of the application. The socket, REST, the peer,
/// the capture, the accessibility service, the package manager and `PUT
/// /device/applications` are faked; every deadline runs on one [ManualTimers].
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
  late FakeDeviceApplicationsRepository inventories;
  late FakeInstalledApplications tablet;
  late ApplicationInventoryCoordinator inventoryCoordinator;
  late List<String> inventoryLog;

  late DeviceSessionBloc sessionBloc;
  late DeviceRealtimeBloc realtimeBloc;
  late RemoteSessionBloc remoteSessionBloc;
  late SignalingBloc signalingBloc;
  late WebRtcSessionBloc webRtcBloc;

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
    inventories = FakeDeviceApplicationsRepository();
    tablet = FakeInstalledApplications();
    inventoryLog = [];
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
      iceConfigurations: FakeIceConfigurationSource(),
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
    inventoryCoordinator = ApplicationInventoryCoordinator(
      sessionBloc: sessionBloc,
      realtimeBloc: realtimeBloc,
      loginEvents: loginEvents,
      reporter: ApplicationInventoryReporter(
        applications: tablet,
        repository: inventories,
        timerFactory: timers.factory,
        clock: () => timers.now,
        log: inventoryLog.add,
        warn: inventoryLog.add,
      ),
    )..start();

    disposers = [
      inventoryCoordinator.dispose,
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
      tablet.close,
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

  /// In steps, so an answer can set the next deadline before the clock passes
  /// it.
  Future<void> elapse(Duration duration) async {
    var left = duration;
    while (left > Duration.zero) {
      final step = left < s(5) ? left : s(5);
      timers.elapse(step);
      await settle();
      left -= step;
    }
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

  final updated = tabletChecks(jaguar('3.5.0', '19'));

  test('READY: one inventory, with no screen, no consent and no accessibility',
      () async {
    await ready();
    expect(inventories.sent, isEmpty);
    await elapse(s(5));
    expect(inventories.sent, hasLength(1));
    expect(inventories.sent.single.installedCount, 1);

    expect(screenCapture.dialogs, isEmpty);
    expect(accessibility.taps, isEmpty);
    expect(peerFactory.created, isEmpty);
    expect(client.joinedSessionIds, isEmpty);
  });

  test('no valid credential: nothing is checked or sent', () async {
    authRepository.loginResult = loginUnreachable;
    sessionBloc.add(const DeviceSessionStarted());
    await settle();
    inventoryCoordinator.onAppResumed();
    await elapse(s(4));
    expect(tablet.checkCount, 0);
    expect(tablet.isWatching, isFalse);
  });

  test('a reconnection reports what changed during the cut, and only that',
      () async {
    await ready();
    await elapse(s(60));

    await client.emit(const RealtimeDisconnected());
    tablet.checks = updated;
    await connectSocket();
    await elapse(s(5));
    expect(inventories.sent, hasLength(2));

    await elapse(s(60));
    await client.emit(const RealtimeDisconnected());
    await connectSocket();
    await elapse(s(5));
    expect(inventories.sent, hasLength(2), reason: 'nothing new');
    expect(tablet.checkCount, 3);
  });

  test('opened again: a change made while the app was frozen is found',
      () async {
    await ready();
    await elapse(s(60));
    tablet.checks = updated;
    inventoryCoordinator.onAppResumed();
    await elapse(s(5));
    expect(inventories.sent, hasLength(2));
  });

  test('credential revoked: nothing more is watched or sent', () async {
    await ready();
    await elapse(s(5));
    authRepository.loginResult = loginRejected;
    await client.emit(const RealtimeServerDisconnected());
    await settle();
    await elapse(s(1));
    expect(sessionBloc.state, isA<DeviceSessionCredentialRefused>());
    expect(tablet.isWatching, isFalse);
    await elapse(const Duration(hours: 1));
    expect(inventories.sent, hasLength(1));
  });

  group('the assistance goes on when the inventory', () {
    /// A whole assistance with the inventory in the state [arrange] leaves it.
    Future<void> assistanceWorks({required void Function() arrange}) async {
      arrange();
      final (peer, channel) = await reachActiveAssistance();
      await elapseWithHeartbeats(s(65));
      await tablet.change(updated);
      inventoryCoordinator.onAppResumed();
      await elapseWithHeartbeats(s(65));

      expect(remoteSessionBloc.state, isA<RemoteSessionActive>());
      expect(authorityConfirmed(), isTrue);
      expect(screenCapture.transmitting, isTrue);
      expect(screenCapture.dialogs, [testRemoteSessionId], reason: 'one');
      expect(await tapRuns(channel, 'after'), isTrue);
      expect(peer.isClosed, isFalse);
      expect(remoteSessionRepository.closedIds, isEmpty);
    }

    test('cannot be sent', () => assistanceWorks(
      arrange: () => inventories.answers.addAll(
        List.filled(20, const InventoryFailed(NetworkFailure())),
      ),
    ));

    test('is refused', () => assistanceWorks(
      arrange: () => inventories.answers.add(
        const InventoryPackagesUnknown([jaguarId]),
      ),
    ));

    test('never gets an answer',
        () => assistanceWorks(arrange: () => inventories.hold = true));

    test('cannot be read', () => assistanceWorks(
      arrange: () => tablet.checks = const [ApplicationCheckFailed(jaguarId)],
    ));

    test('works', () => assistanceWorks(arrange: () {}));
  });

  test('nothing logged carries a credential, a token or an identifier',
      () async {
    inventories.answers.addAll(const [
      InventoryFailed(NetworkFailure()),
      InventoryRateLimited(Duration(seconds: 90)),
      InventoryPackagesUnknown([yaguarId]),
    ]);
    await ready();
    for (var i = 0; i < 6; i++) {
      await elapse(s(60));
    }
    expect(inventories.sent, hasLength(3));
    expect(inventoryLog, isNotEmpty);
    for (final line in inventoryLog) {
      for (final secret in [
        testDeviceJwt,
        testDeviceSecret,
        testDeviceId,
        testPublicId,
        'Bearer',
      ]) {
        expect(line, isNot(contains(secret)));
      }
    }
  });
}
