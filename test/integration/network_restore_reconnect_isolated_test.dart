// R1 of the Prompt 44 audit, reproduced with the real transport (Prompt 46).
//
// Real SocketIoDeviceRealtimeClient (socket_io_client 3.1.6) with the
// production reconnection settings (2 s, doubling, ±50 %, at most 20 s; 10 s
// connect timeout) + real DeviceRealtimeBloc, against a real socket.io 4.8.1
// server (tool/realtime_harness/heartbeat_server.js, 10 s / 10 s like the
// backend). Between them, a TCP relay inside this test stands for the Wi-Fi:
// cutting it destroys every connection and refuses new ones at once, which is
// what a tablet without a network sees (Android destroys the sockets of a lost
// network; a connection attempt fails immediately).
//
// For each cut it measures the time from the network coming back to the
// channel being connected again:
//
//   baseline   nothing reports the network: the package's backoff decides
//   network    the monitor reports `available` the moment it is back
//
// Skipped unless NETWORK_HARNESS is set and the server is running:
//
//   HEARTBEAT_PORT=3130 PING_INTERVAL_MS=10000 PING_TIMEOUT_MS=10000 \
//     NODE_PATH=<scratch>/node_modules node tool/realtime_harness/heartbeat_server.js
//   NETWORK_HARNESS=1 flutter test test/integration/network_restore_reconnect_isolated_test.dart
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/realtime/socket_io_device_realtime_client.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';
import 'package:remote_control_device/features/device/domain/realtime/network_availability.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';

import '../fakes/device_fakes.dart';
import '../fakes/realtime_fakes.dart';

const int _upstreamPort = 3130;
const int _relayPort = 3131;

/// The Wi-Fi: a TCP relay that can be cut.
class _WifiRelay {
  ServerSocket? _server;
  bool _cut = false;
  final Set<Socket> _open = {};
  int refused = 0;

  Future<void> start() async {
    final server = await ServerSocket.bind('127.0.0.1', _relayPort);
    _server = server;
    server.listen((client) async {
      if (_cut) {
        refused++;
        client.destroy();
        return;
      }
      final Socket upstream;
      try {
        upstream = await Socket.connect('127.0.0.1', _upstreamPort);
      } on SocketException {
        client.destroy();
        return;
      }
      _open
        ..add(client)
        ..add(upstream);
      void pipe(Socket from, Socket to) {
        from.listen(
          (data) {
            try {
              to.add(data);
            } on Object {
              to.destroy();
            }
          },
          onDone: to.destroy,
          onError: (Object _) => to.destroy(),
          cancelOnError: true,
        );
      }

      pipe(client, upstream);
      pipe(upstream, client);
    });
  }

  void cut() {
    _cut = true;
    for (final socket in _open) {
      socket.destroy();
    }
    _open.clear();
  }

  void restore() => _cut = false;

  Future<void> close() async {
    cut();
    await _server?.close();
  }
}

Future<void> _until(bool Function() predicate, Duration timeout) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  final harness = Platform.environment['NETWORK_HARNESS'] != null;
  final results = <String>[];

  group(
    'network restored, real transport',
    skip: harness
        ? false
        : 'needs NETWORK_HARNESS=1 and heartbeat_server.js on 3130',
    () {
      late _WifiRelay wifi;
      late SocketIoDeviceRealtimeClient client;
      late FakeNetworkAvailabilityMonitor network;
      late DeviceRealtimeBloc bloc;
      late List<(DateTime, DeviceRealtimeSignal)> signals;
      late StreamSubscription<DeviceRealtimeSignal> subscription;

      setUp(() async {
        wifi = _WifiRelay();
        await wifi.start();
        // The production reconnection settings: AppConfig's defaults.
        client = SocketIoDeviceRealtimeClient(
          config: const AppConfig(backendBaseUrl: 'http://127.0.0.1:$_relayPort'),
        );
        network = FakeNetworkAvailabilityMonitor();
        final tokenStore = InMemoryDeviceTokenStore()..save(testDeviceJwt);
        final storage = FakeDeviceCredentialsStorage(testCredentials);
        bloc = DeviceRealtimeBloc(
          client: client,
          tokenStore: tokenStore,
          renewDeviceToken: RenewDeviceToken(
            loadDeviceCredentials: LoadDeviceCredentials(storage),
            authenticateDevice: AuthenticateDevice(
              FakeDeviceAuthRepository(tokenStore: tokenStore),
            ),
          ),
          networkMonitor: network,
        );
        signals = [];
        subscription = client.signals.listen(
          (signal) => signals.add((DateTime.now(), signal)),
        );
        bloc.add(const DeviceRealtimeStartRequested());
        await _until(
          () => bloc.state is DeviceRealtimeConnected,
          const Duration(seconds: 10),
        );
      });

      tearDown(() async {
        await subscription.cancel();
        await bloc.close();
        await network.close();
        await wifi.close();
      });

      /// Cuts the Wi-Fi for [cut], brings it back and returns how long the
      /// channel took to be connected again, counted from the return.
      Future<Duration> cutAndRestore(
        Duration cut, {
        required bool reportNetwork,
      }) async {
        wifi.cut();
        if (reportNetwork) await network.report(NetworkAvailabilityChange.lost);
        await _until(
          () => bloc.state is! DeviceRealtimeConnected,
          const Duration(seconds: 5),
        );
        await Future<void>.delayed(cut);
        final phaseAtReturn = client.transportPhase;
        final back = DateTime.now();
        wifi.restore();
        if (reportNetwork) {
          await network.report(NetworkAvailabilityChange.available);
        }
        await _until(
          () => bloc.state is DeviceRealtimeConnected,
          const Duration(seconds: 40),
        );
        final took = DateTime.now().difference(back);
        final attempts = signals
            .where((entry) => entry.$2 is RealtimeReconnectAttempt)
            .length;
        results.add(
          '${reportNetwork ? 'network ' : 'baseline'}  cut ${cut.inSeconds} s'
          '  phase at return: ${phaseAtReturn.name.padRight(10)}'
          '  return -> connected: ${took.inMilliseconds} ms'
          '  (reconnect attempts so far: $attempts, refused during the cut: '
          '${wifi.refused})',
        );
        return took;
      }

      for (final seconds in [5, 9]) {
        for (var run = 1; run <= 3; run++) {
          test('baseline, ${seconds}s cut, run $run: the transport backoff '
              'decides', () async {
            await cutAndRestore(
              Duration(seconds: seconds),
              reportNetwork: false,
            );
          }, timeout: const Timeout(Duration(seconds: 90)));

          test('network reported, ${seconds}s cut, run $run: connected '
              'within a second of the return', () async {
            final took = await cutAndRestore(
              Duration(seconds: seconds),
              reportNetwork: true,
            );
            expect(took, lessThan(const Duration(seconds: 1)));
          }, timeout: const Timeout(Duration(seconds: 90)));
        }
      }

      test('a network that comes back unusable costs one attempt, then the '
          'transport backs off again', () async {
        wifi.cut();
        await _until(
          () => bloc.state is! DeviceRealtimeConnected,
          const Duration(seconds: 5),
        );
        await Future<void>.delayed(const Duration(seconds: 3));
        final refusedBefore = wifi.refused;
        await network.report(NetworkAvailabilityChange.available);
        // Still cut: the attempt made for the event is refused, and over the
        // next 3 s the package makes at most its own first two retries
        // (1-3 s, then 2-6 s).
        await Future<void>.delayed(const Duration(seconds: 3));
        final made = wifi.refused - refusedBefore;
        results.add('unusable network: $made connections in 3 s after the event');
        expect(made, inInclusiveRange(1, 3));
        wifi.restore();
        await _until(
          () => bloc.state is DeviceRealtimeConnected,
          const Duration(seconds: 40),
        );
      }, timeout: const Timeout(Duration(seconds: 90)));
    },
  );

  tearDownAll(() {
    if (results.isEmpty) return;
    // ignore: avoid_print
    print('\n${results.join('\n')}\n');
  });
}
