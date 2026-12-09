import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/domain/entities/device_realtime_confirmation.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_client.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';
import 'package:remote_control_device/features/device/domain/realtime/heartbeat_watchdog.dart';
import 'package:remote_control_device/features/device/domain/realtime/network_availability.dart';
import 'package:remote_control_device/features/device/domain/realtime/realtime_heartbeat_policy.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';

import '../../../fakes/device_fakes.dart';
import '../../../fakes/manual_timers.dart';
import '../../../fakes/realtime_fakes.dart';

const RealtimeHeartbeatPolicy policy1010 = RealtimeHeartbeatPolicy(
  pingInterval: Duration(seconds: 10),
  pingTimeout: Duration(seconds: 10),
);

const available = NetworkAvailabilityChange.available;
const validated = NetworkAvailabilityChange.validated;
const lost = NetworkAvailabilityChange.lost;

/// Prompt 46 (R1 of the Prompt 44 audit): the realtime channel starts a
/// connection attempt as soon as Android has a network again, instead of at
/// the end of socket_io_client's reconnection backoff.
///
/// The fake client stands for the package: [FakeDeviceRealtimeClient.phase]
/// says whether its Manager is waiting on its backoff or in the middle of an
/// attempt, and every `connect` the bloc makes is a new socket (the real
/// client releases the previous one first). What the network event must never
/// do is checked alongside: grant anything, or bring forward a wait the
/// backend asked for.
void main() {
  late FakeDeviceRealtimeClient client;
  late FakeNetworkAvailabilityMonitor network;
  late FakeDeviceAuthRepository authRepository;
  late DeviceTokenStore tokenStore;
  late ManualTimers timers;
  late HeartbeatWatchdog watchdog;
  late DeviceRealtimeBloc bloc;
  late List<DeviceRealtimeState> states;

  const confirmation = DeviceRealtimeConfirmation(
    deviceId: testDeviceId,
    publicId: testPublicId,
  );

  setUp(() async {
    timers = ManualTimers();
    client = FakeDeviceRealtimeClient();
    network = FakeNetworkAvailabilityMonitor();
    final storage = FakeDeviceCredentialsStorage(testCredentials);
    tokenStore = InMemoryDeviceTokenStore()..save(testDeviceJwt);
    authRepository = FakeDeviceAuthRepository(
      loginResult: const Ok(testRenewedSession),
      tokenStore: tokenStore,
    );
    watchdog = HeartbeatWatchdog(
      timerFactory: timers.factory,
      monotonicClock: () => timers.now,
      wallClock: () => DateTime.utc(2026, 12, 7).add(timers.now),
      elapsedRealtimeClock: () => timers.now.inMicroseconds * 1000,
    );
    bloc = DeviceRealtimeBloc(
      client: client,
      tokenStore: tokenStore,
      renewDeviceToken: RenewDeviceToken(
        loadDeviceCredentials: LoadDeviceCredentials(storage),
        authenticateDevice: AuthenticateDevice(authRepository),
      ),
      timerFactory: timers.factory,
      clock: () => DateTime.utc(2026, 12, 7).add(timers.now),
      heartbeatWatchdog: watchdog,
      networkMonitor: network,
    );
    states = [];
    bloc.stream.listen(states.add);
  });

  tearDown(() async {
    await bloc.close();
    await network.close();
  });

  Future<void> elapse(Duration duration) async {
    timers.elapse(duration);
    await pumpEventQueue();
  }

  Future<void> start() async {
    bloc.add(const DeviceRealtimeStartRequested());
    await pumpEventQueue();
  }

  Future<void> connect() async {
    client.phase = RealtimeTransportPhase.connected;
    await client.emit(const RealtimeConnected(heartbeat: policy1010));
    await client.emit(const RealtimeIdentityConfirmed(confirmation));
    await pumpEventQueue();
    expect(bloc.state, const DeviceRealtimeConnected(confirmation: confirmation));
  }

  /// The Wi-Fi went: Android destroyed the socket and the transport is
  /// retrying on its backoff, its attempts failing at once with no network.
  Future<void> wifiGone() async {
    client.phase = RealtimeTransportPhase.waiting;
    await client.emit(const RealtimeDisconnected());
    await network.report(lost);
    await client.emit(const RealtimeReconnectAttempt());
    await client.emit(const RealtimeConnectFailed());
    expect(bloc.state, const DeviceRealtimeReconnecting());
  }

  Future<void> connectedThenWifiGone() async {
    await start();
    await connect();
    await wifiGone();
  }

  int sockets() => client.connectedWithTokens.length;

  group('the network comes back', () {
    test('3-5. while the transport waits on its backoff: a new socket at '
        'once, with the current token', () async {
      await connectedThenWifiGone();
      expect(sockets(), 1);

      await network.report(available);

      expect(sockets(), 2);
      expect(client.connectedWithTokens.last, testDeviceJwt);
      expect(bloc.state, const DeviceRealtimeReconnecting());
    });

    test('a token renewed meanwhile is the one presented', () async {
      await connectedThenWifiGone();
      tokenStore.save(testRenewedDeviceJwt);

      await network.report(validated);

      expect(client.connectedWithTokens.last, testRenewedDeviceJwt);
    });

    test('1, 23. the new socket counts as connected only when its handshake '
        'is accepted', () async {
      await connectedThenWifiGone();
      await network.report(available);
      client.phase = RealtimeTransportPhase.attempting;
      expect(bloc.state, isNot(isA<DeviceRealtimeConnected>()));

      await connect();
      expect(sockets(), 2);
    });

    test('available then validated a moment later: one attempt, not two',
        () async {
      await connectedThenWifiGone();
      await network.report(available);
      client.phase = RealtimeTransportPhase.attempting;
      await elapse(const Duration(milliseconds: 600));

      await network.report(validated);
      expect(sockets(), 2);
    });

    test('6. the network is back but still unusable: one attempt, then the '
        'transport backs off as usual', () async {
      await connectedThenWifiGone();
      await network.report(available);
      client.phase = RealtimeTransportPhase.waiting;
      await client.emit(const RealtimeConnectFailed());
      await client.emit(const RealtimeReconnectAttempt());
      await client.emit(const RealtimeConnectFailed());

      expect(sockets(), 2, reason: 'the transport retries; the bloc does not');
      expect(bloc.state, const DeviceRealtimeReconnecting());
    });

    test('during an attempt: it is left alone, and if it fails the next one '
        'starts at once', () async {
      await connectedThenWifiGone();
      client.phase = RealtimeTransportPhase.attempting;

      await network.report(available);
      expect(sockets(), 1, reason: 'the attempt on its way is not killed');

      client.phase = RealtimeTransportPhase.waiting;
      await client.emit(const RealtimeConnectFailed());
      expect(sockets(), 2);

      // That one failing too is the transport's business again.
      await client.emit(const RealtimeConnectFailed());
      expect(sockets(), 2);
    });

    test('during an attempt that succeeds: nothing more', () async {
      await connectedThenWifiGone();
      client.phase = RealtimeTransportPhase.attempting;
      await network.report(available);

      await connect();
      client.phase = RealtimeTransportPhase.waiting;
      await client.emit(const RealtimeDisconnected());
      expect(sockets(), 1);
    });

    test('validated arriving within a second of an attempt that failed fast '
        'waits for the outcome of the transport\'s next attempt', () async {
      await connectedThenWifiGone();
      await network.report(available); // socket 2
      client.phase = RealtimeTransportPhase.waiting;
      await client.emit(const RealtimeConnectFailed());
      await elapse(const Duration(milliseconds: 300));

      await network.report(validated);
      expect(sockets(), 2, reason: 'not two attempts within a second');

      await client.emit(const RealtimeConnectFailed());
      expect(sockets(), 3);
    });

    test('20-21. two cuts in a row: one attempt per return', () async {
      await connectedThenWifiGone();
      await network.report(available);
      await connect();
      await elapse(const Duration(seconds: 5));

      await wifiGone();
      await network.report(available);
      expect(sockets(), 3);
      await connect();
    });

    test('a burst of events costs at most one attempt now and one deferred',
        () async {
      await connectedThenWifiGone();
      for (var i = 0; i < 10; i++) {
        await network.report(i.isEven ? available : validated);
      }
      expect(sockets(), 2);
      await client.emit(const RealtimeConnectFailed());
      expect(sockets(), 3);
      await client.emit(const RealtimeConnectFailed());
      expect(sockets(), 3);
    });
  });

  group('events that change nothing', () {
    test('2. losing the network decides nothing by itself', () async {
      await start();
      await connect();
      await network.report(lost);
      expect(bloc.state, const DeviceRealtimeConnected(confirmation: confirmation));
      expect(sockets(), 1);
    });

    test('a network event while connected', () async {
      await start();
      await connect();
      await network.report(available);
      await network.report(validated);
      expect(sockets(), 1);
      expect(client.disconnectCount, 0);
    });

    test('a network event while no channel is wanted', () async {
      await network.report(available);
      expect(sockets(), 0);

      await start();
      await connect();
      bloc.add(const DeviceRealtimeStopRequested());
      await pumpEventQueue();
      await network.report(available);
      expect(sockets(), 1);
    });

    test('11, 22. a PING of the replaced socket counts for nothing', () async {
      await connectedThenWifiGone();
      await network.report(available);
      client.phase = RealtimeTransportPhase.attempting;

      await client.emit(const RealtimeHeartbeat());
      expect(bloc.state, const DeviceRealtimeReconnecting());
    });
  });

  group('waits the backend asked for', () {
    test('7. DEVICE_AUTH_UNAVAILABLE: the backoff is not brought forward',
        () async {
      await start();
      await connect();
      await client.emit(const RealtimeHandshakeUnavailable());
      expect(timers.pending, isNotEmpty);
      final before = sockets();

      await network.report(available);
      expect(sockets(), before);
    });

    test('a refused handshake past the first renewal: its backoff stands',
        () async {
      await start();
      await connect();
      await client.emit(const RealtimeHandshakeRejected()); // renews at once
      await client.emit(const RealtimeHandshakeRejected()); // waits 15 s
      final logins = authRepository.loginCount;
      final before = sockets();

      await network.report(available);
      expect(sockets(), before);
      expect(authRepository.loginCount, logins);
    });

    test('a login that could not reach the backend is retried at once',
        () async {
      await start();
      await connect();
      authRepository.loginResult = const Err(NetworkFailure());
      await client.emit(const RealtimeHandshakeRejected());
      expect(bloc.state, const DeviceRealtimeConnectionError());
      final logins = authRepository.loginCount;

      authRepository.loginResult = const Ok(testRenewedSession);
      await network.report(available);
      expect(authRepository.loginCount, logins + 1);
      expect(client.connectedWithTokens.last, testRenewedDeviceJwt);
    });

    test('a login already in flight opens the next socket itself', () async {
      await start();
      await connect();
      authRepository.loginGate = Completer<void>();
      await client.emit(const RealtimeHandshakeRejected());
      final before = sockets();

      await network.report(available);
      expect(sockets(), before);
      expect(authRepository.loginCount, 1);

      authRepository.loginGate!.complete();
      await pumpEventQueue();
      expect(sockets(), before + 1);
    });
  });

  group('heartbeat', () {
    test('12. overdue, and a network appears: a new socket replaces the '
        'silent one', () async {
      await start();
      await connect();
      await elapse(const Duration(seconds: 13));
      expect(bloc.state, isA<DeviceRealtimeHeartbeatOverdue>());

      await network.report(available);
      expect(sockets(), 2);
      expect(bloc.state, const DeviceRealtimeReconnecting());
      expect(watchdog.isOverdue, isFalse, reason: 'nothing is watched');
    });

    test('overdue without any network event: the stall backstop as before',
        () async {
      await start();
      await connect();
      await elapse(const Duration(seconds: 13));
      expect(sockets(), 1);
      await elapse(const Duration(seconds: 12));
      expect(sockets(), 2);
    });
  });
}
