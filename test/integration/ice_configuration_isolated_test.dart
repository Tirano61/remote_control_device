// Prompt 49: the ICE configuration end to end with real HTTP and Socket.IO,
// against a real remote_control_backend (with Prompt 42) on a disposable
// PostgreSQL, with the credentials it issues checked by a real coturn:
//
//   the tablet's graph --> relay 127.0.0.1:3010 --> backend 127.0.0.1:3200
//   this test as the technician -----------------> backend 127.0.0.1:3200
//   the credentials a peer was given ------------> coturn (through ice_lab.js)
//
// Real ApiClient, login and renewal, AuthenticatedDeviceRequest, REST
// repositories, IceConfigurationRepositoryImpl, RemoteSessionIceConfigurations,
// SocketIoDeviceRealtimeClient, every bloc and every coordinator. What the host
// does not have is faked: libwebrtc (the peer connection), the screen and the
// accessibility service. So this proves what a peer connection is *given* and
// that coturn accepts it. That a connection really travels through the relay is
// only shown on a tablet: see docs/ICE_TURN_INTEGRATION.md, "Validation".
//
// It creates a technician and a device of its own. Run it only against a
// disposable backend, started by tool/realtime_harness/ice_lab.js.
//
// Skipped unless ICE_HARNESS is set:
//
//   ICE_HARNESS=1
//   ICE_LAB_ENV          the JSON file with the lab's accounts
//   ICE_RELAY   (http://127.0.0.1:3010)   what the tablet's graph talks to
//   ICE_CTL     (http://127.0.0.1:3011)   the relay's control port
//   ICE_BACKEND (http://127.0.0.1:3200)   what the technician talks to
//   ICE_LAB     (http://127.0.0.1:3012)   ice_lab.js
//   ICE_REAL_EXPIRY=1    also wait for a 300 s credential to expire (6 min)
@Timeout(Duration(minutes: 12))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/remote_session_coordinator.dart';
import 'package:remote_control_device/app/signaling_coordinator.dart';
import 'package:remote_control_device/app/support_coordinator.dart';
import 'package:remote_control_device/app/webrtc_coordinator.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/realtime/socket_io_device_realtime_client.dart';
import 'package:remote_control_device/features/device/data/repositories/device_auth_repository_impl.dart';
import 'package:remote_control_device/features/device/domain/entities/device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/check_device_status.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/domain/usecases/suspend_device_authorization.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/session/device_session_bloc.dart';
import 'package:remote_control_device/features/remote_session/data/datasources/remote_session_remote_data_source.dart';
import 'package:remote_control_device/features/remote_session/data/repositories/remote_session_repository_impl.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';
import 'package:remote_control_device/features/signaling/presentation/bloc/signaling/signaling_bloc.dart';
import 'package:remote_control_device/features/support/data/datasources/support_remote_data_source.dart';
import 'package:remote_control_device/features/support/data/repositories/support_repository_impl.dart';
import 'package:remote_control_device/features/support/domain/usecases/accept_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/cancel_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/load_current_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/reject_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/request_support.dart';
import 'package:remote_control_device/features/support/presentation/bloc/support/support_bloc.dart';
import 'package:remote_control_device/features/webrtc/data/datasources/ice_configuration_remote_data_source.dart';
import 'package:remote_control_device/features/webrtc/data/repositories/ice_configuration_repository_impl.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_connection_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/remote_session_ice_configurations.dart';
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../fakes/device_fakes.dart';
import '../fakes/remote_control_fakes.dart';
import '../fakes/remote_session_fakes.dart';
import '../fakes/screen_capture_fakes.dart';
import '../fakes/webrtc_fakes.dart';

final Map<String, String> _env = Platform.environment;
final bool _enabled = _env['ICE_HARNESS'] != null;
final String _relay = _env['ICE_RELAY'] ?? 'http://127.0.0.1:3010';
final String _ctl = _env['ICE_CTL'] ?? 'http://127.0.0.1:3011';
final String _backend = _env['ICE_BACKEND'] ?? 'http://127.0.0.1:3200';
final String _lab = _env['ICE_LAB'] ?? 'http://127.0.0.1:3012';

final HttpClient _http = HttpClient();

Future<(int, Object?)> _call(
  String method,
  String url, {
  String? bearer,
  Object? body,
}) async {
  final request = await _http.openUrl(method, Uri.parse(url));
  request.headers.contentType = ContentType.json;
  if (bearer != null) request.headers.set('authorization', 'Bearer $bearer');
  if (body != null) request.write(jsonEncode(body));
  final response = await request.close();
  final text = await response.transform(utf8.decoder).join();
  return (response.statusCode, text.isEmpty ? null : jsonDecode(text));
}

Future<Map<String, dynamic>> _ok(
  String method,
  String path, {
  String? bearer,
  Object? body,
}) async {
  final (status, json) = await _call(
    method,
    '$_backend$path',
    bearer: bearer,
    body: body,
  );
  if (status >= 300) throw StateError('$method $path → $status $json');
  return json! as Map<String, dynamic>;
}

/// Restarts the isolated backend with exactly this ICE configuration.
Future<void> _configureBackend({
  bool stun = false,
  List<String> turn = const [],
  int ttlSeconds = 3600,
  Map<String, String> env = const {},
}) async {
  final (_, answer) = await _call(
    'POST',
    '$_lab/backend',
    body: {'stun': stun, 'turn': turn, 'ttlSeconds': ttlSeconds, 'env': env},
  );
  expect((answer! as Map)['up'], isTrue, reason: 'backend up');
}

/// coturn's verdict on a pair of credentials.
Future<Map<String, dynamic>> _coturn(
  WebRtcIceServer server, {
  String transport = 'udp',
  String? credential,
  String? username,
}) async {
  final (_, answer) = await _call(
    'POST',
    '$_lab/turn',
    body: {
      'username': username ?? server.username,
      'credential': credential ?? server.credential,
      'transport': transport,
    },
  );
  return answer! as Map<String, dynamic>;
}

Future<void> _fault(Map<String, Object?> command) =>
    _call('POST', '$_ctl/ctl', body: command);

Future<List<Map<String, dynamic>>> _relayEvents() async {
  final (_, json) = await _call('GET', '$_ctl/log');
  return ((json! as Map)['events'] as List).cast<Map<String, dynamic>>();
}

Future<int> _mark() async => (await _relayEvents()).length;

Future<List<Map<String, dynamic>>> _iceSince(int mark) async => [
  for (final event in (await _relayEvents()).skip(mark))
    if (event['ev'] == 'ice') event,
];

Future<void> _until(
  FutureOr<bool> Function() condition,
  String reason, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('timed out: $reason');
}

/// The technician: REST and a `/technicians` socket. It sends offers that only
/// have to be told apart; what answers them is the tablet's production graph.
class _Technician {
  _Technician(this.token);

  final String token;
  late io.Socket _socket;
  int _offers = 0;

  final List<String> answers = [];
  final List<String> candidates = [];

  Future<void> connect() async {
    _socket = io.io(
      '$_backend/technicians',
      io.OptionBuilder()
          .setTransports(const ['websocket'])
          .disableAutoConnect()
          .enableForceNew()
          .setAuth({'token': token})
          .build(),
    );
    _socket
      ..on(
        'webrtc:answer',
        (data) => answers.add((data as Map)['sdp'] as String),
      )
      ..on(
        'webrtc:ice-candidate',
        (data) => candidates.add((data as Map)['candidate'] as String),
      )
      ..connect();
    await _until(() => _socket.connected, 'technician socket');
  }

  Future<Map<String, dynamic>> _emit(String event, Object payload) async {
    final ack = Completer<Map<String, dynamic>>();
    _socket.emitWithAck(
      event,
      payload,
      ack: (Object? data) => ack.complete((data! as Map).cast()),
    );
    return ack.future.timeout(const Duration(seconds: 10));
  }

  /// Joins once the tablet is in the room too.
  Future<void> join(String sessionId) async {
    await _emit('remote-session:join', {'remoteSessionId': sessionId});
  }

  /// An offer from a new connection of the console, as every recovery makes.
  Future<Map<String, dynamic>> offer(String sessionId) {
    _offers++;
    return _emit('webrtc:offer', {
      'remoteSessionId': sessionId,
      'sdp':
          'v=0\r\no=- ${DateTime.now().microsecondsSinceEpoch}$_offers 2 '
          'IN IP4 127.0.0.1\r\ns=-\r\n',
    });
  }

  void dispose() => _socket.dispose();
}

/// What the tablet runs, with libwebrtc, the screen and the accessibility
/// service faked.
class _Tablet {
  _Tablet(DeviceCredentials credentials) {
    final config = AppConfig(
      backendBaseUrl: _relay,
      realtimeConnectTimeout: const Duration(seconds: 3),
      realtimeReconnectionDelay: const Duration(milliseconds: 300),
      realtimeReconnectionDelayMax: const Duration(seconds: 1),
      realtimeReauthRetryDelay: const Duration(seconds: 1),
      realtimeRecoveryBackoff: const [Duration(seconds: 1)],
      realtimeStableConnectionPeriod: const Duration(seconds: 2),
    );
    final storage = FakeDeviceCredentialsStorage(credentials);
    final api = ApiClient(config: config, tokenStore: tokenStore);
    final authRepository = DeviceAuthRepositoryImpl(
      remoteDataSource: DeviceAuthRemoteDataSourceImpl(api),
      tokenStore: tokenStore,
    );
    final load = LoadDeviceCredentials(storage);
    final authenticate = AuthenticateDevice(authRepository);
    final renew = RenewDeviceToken(
      loadDeviceCredentials: load,
      authenticateDevice: authenticate,
    );
    final request = AuthenticatedDeviceRequest(
      renewDeviceToken: renew,
      revocation: revocation,
    );
    final channel = SocketIoDeviceRealtimeClient(config: config);
    final supportRepository = SupportRepositoryImpl(
      remoteDataSource: SupportRemoteDataSourceImpl(api),
      authenticatedRequest: request,
    );
    final sessionRepository = RemoteSessionRepositoryImpl(
      remoteDataSource: RemoteSessionRemoteDataSourceImpl(api),
      authenticatedRequest: request,
    );
    session = DeviceSessionBloc(
      loadDeviceCredentials: load,
      authenticateDevice: authenticate,
      checkDeviceStatus: CheckDeviceStatus(authRepository),
      suspendDeviceAuthorization: SuspendDeviceAuthorization(authRepository),
      retryBackoff: const [Duration(seconds: 1)],
    );
    realtime = DeviceRealtimeBloc(
      client: channel,
      tokenStore: tokenStore,
      renewDeviceToken: renew,
      reauthRetryDelay: config.realtimeReauthRetryDelay,
      recoveryBackoff: config.realtimeRecoveryBackoff,
      stableConnectionPeriod: config.realtimeStableConnectionPeriod,
    );
    support = SupportBloc(
      requestSupport: RequestSupport(supportRepository),
      loadCurrentSupportRequest: LoadCurrentSupportRequest(supportRepository),
      acceptSupportRequest: AcceptSupportRequest(supportRepository),
      rejectSupportRequest: RejectSupportRequest(supportRepository),
      cancelSupportRequest: CancelSupportRequest(supportRepository),
    );
    remoteSession = RemoteSessionBloc(
      loadCurrentRemoteSession: LoadCurrentRemoteSession(sessionRepository),
      closeRemoteSession: CloseRemoteSession(sessionRepository),
      endedSessionStore: FakeEndedRemoteSessionStore(),
    );
    signaling = SignalingBloc(client: channel);
    webRtc = WebRtcSessionBloc(
      peerConnectionFactory: peers,
      signaling: signaling,
      iceConfigurations: RemoteSessionIceConfigurations(
        repository: IceConfigurationRepositoryImpl(
          remoteDataSource: IceConfigurationRemoteDataSourceImpl(api),
          authenticatedRequest: request,
          tokenStore: tokenStore,
        ),
        tokenStore: tokenStore,
        log: log.add,
      ),
      screenCapture: capture,
      remoteControl: FakeRemoteControlAccessibilityClient(),
    );
    _coordinators = [
      (DeviceRealtimeCoordinator(
        sessionBloc: session,
        realtimeBloc: realtime,
        credentialRevocation: revocation,
      )..start()).dispose,
      (SupportCoordinator(
        realtimeClient: channel,
        realtimeBloc: realtime,
        sessionBloc: session,
        supportBloc: support,
      )..start()).dispose,
      (RemoteSessionCoordinator(
        realtimeClient: channel,
        realtimeBloc: realtime,
        sessionBloc: session,
        supportBloc: support,
        remoteSessionBloc: remoteSession,
      )..start()).dispose,
      (SignalingCoordinator(
        realtimeBloc: realtime,
        remoteSessionBloc: remoteSession,
        signalingBloc: signaling,
      )..start()).dispose,
      (WebRtcCoordinator(
        signalingBloc: signaling,
        remoteSessionBloc: remoteSession,
        webRtcBloc: webRtc,
      )..start()).dispose,
    ];
  }

  final tokenStore = InMemoryDeviceTokenStore();
  final revocation = DeviceCredentialRevocation();
  final peers = FakeWebRtcPeerConnectionFactory();
  final capture = FakeScreenCaptureClient();
  final List<String> log = [];
  late final DeviceSessionBloc session;
  late final DeviceRealtimeBloc realtime;
  late final SupportBloc support;
  late final RemoteSessionBloc remoteSession;
  late final SignalingBloc signaling;
  late final WebRtcSessionBloc webRtc;
  late final List<Future<void> Function()> _coordinators;

  bool get isConfirmed {
    final state = remoteSession.state;
    return state is RemoteSessionLive && !state.isSuspended;
  }

  Future<void> start() async {
    session.add(const DeviceSessionStarted());
    await _until(
      () => realtime.state is DeviceRealtimeConnected,
      'tablet online',
    );
  }

  Future<void> dispose() async {
    for (final dispose in _coordinators.reversed) {
      await dispose();
    }
    await webRtc.close();
    await signaling.close();
    await remoteSession.close();
    await support.close();
    await realtime.close();
    await session.close();
    await revocation.dispose();
  }
}

void main() {
  late Map<String, dynamic> accounts;
  late String adminToken;
  late String deviceId;
  late DeviceCredentials credentials;
  late _Technician technician;
  late _Tablet tablet;
  String? sessionId;

  Future<String> login(String email, String password) async =>
      (await _ok(
            'POST',
            '/auth/login',
            body: {'email': email, 'password': password},
          ))['token']
          as String;

  Future<DeviceCredentials> enroll(String id, Object? publicId) async {
    final enrollment = await _ok(
      'POST',
      '/devices/$id/enrollment',
      bearer: adminToken,
    );
    final activation = await _ok(
      'POST',
      '/device-enrollment/activate',
      body: {
        'publicId': publicId,
        'code': enrollment['enrollmentCode'],
        'appVersion': '1.0.0',
      },
    );
    return DeviceCredentials(
      deviceId: activation['deviceId'] as String,
      deviceSecret: activation['deviceSecret'] as String,
    );
  }

  /// A new tablet and technician against a backend configured like this.
  Future<void> scene({
    bool stun = false,
    List<String> turn = const [],
    int ttlSeconds = 3600,
    Map<String, String> env = const {},
  }) async {
    await _configureBackend(
      stun: stun,
      turn: turn,
      ttlSeconds: ttlSeconds,
      env: env,
    );
    adminToken = await login(
      accounts['ADMIN_EMAIL'] as String,
      accounts['ADMIN_PASSWORD'] as String,
    );
    final created = await _ok(
      'POST',
      '/devices',
      bearer: adminToken,
      body: {'name': 'P49 host ${DateTime.now().millisecondsSinceEpoch}'},
    );
    deviceId = created['id'] as String;
    credentials = await enroll(deviceId, created['publicId']);
    final token = await login(
      accounts['TECH_EMAIL'] as String,
      accounts['TECH_PASSWORD'] as String,
    );
    technician = _Technician(token);
    await technician.connect();
    tablet = _Tablet(credentials);
    await tablet.start();
    addTearDown(() async {
      final id = sessionId;
      sessionId = null;
      if (id != null) {
        await _call(
          'POST',
          '$_backend/remote-sessions/$id/close',
          bearer: token,
          body: const <String, Object?>{},
        );
      }
      technician.dispose();
      await tablet.dispose();
    });
  }

  /// The whole flow up to both ends in the signaling room.
  Future<String> startSession() async {
    // The tablet is still reading its current request right after connecting.
    await _until(() => tablet.support.state is SupportIdle, 'support read');
    tablet.support.add(const SupportRequested());
    await _until(() => tablet.support.state is SupportWaiting, 'WAITING');
    final request = (tablet.support.state as SupportWaiting).request;
    await _ok(
      'POST',
      '/support-requests/${request.id}/assign',
      bearer: technician.token,
    );
    await _until(() => tablet.support.state is SupportAssigned, 'ASSIGNED');
    tablet.support.add(const SupportAcceptRequested());
    await _until(() => tablet.support.state is SupportAccepted, 'ACCEPTED');
    final created = await _ok(
      'POST',
      '/remote-sessions',
      bearer: technician.token,
      body: {'supportRequestId': request.id},
    );
    final id = sessionId = created['id'] as String;
    await technician.join(id);
    await _until(
      () => tablet.signaling.state is SignalingJoined,
      'tablet in the room',
    );
    return id;
  }

  Future<void> closeFromConsole(String id) =>
      _ok('POST', '/remote-sessions/$id/close', bearer: technician.token);

  WebRtcIceServer turnOf(WebRtcIceConfiguration configuration) =>
      configuration.iceServers.singleWhere((it) => it.credential != null);

  setUpAll(() async {
    if (!_enabled) return;
    accounts =
        jsonDecode(File(_env['ICE_LAB_ENV']!).readAsStringSync())
            as Map<String, dynamic>;
    await _configureBackend();
    adminToken = await login(
      accounts['ADMIN_EMAIL'] as String,
      accounts['ADMIN_PASSWORD'] as String,
    );
    // Already there on a second run against the same database.
    await _call(
      'POST',
      '$_backend/auth/register',
      bearer: adminToken,
      body: {
        'email': accounts['TECH_EMAIL'],
        'password': accounts['TECH_PASSWORD'],
        'fullName': 'P49 Tecnico',
        'roles': ['tecnico'],
      },
    );
  });

  tearDownAll(() => _http.close(force: true));

  group(
    'Prompt 49 against the isolated backend and coturn',
    skip: !_enabled,
    () {
      test('A, L. without TURN: host candidates only, and the signaling of '
          'always', () async {
        await scene();
        final id = await startSession();
        final mark = await _mark();

        expect((await technician.offer(id))['delivered'], isTrue);
        await _until(() => technician.answers.isNotEmpty, 'answer relayed');

        expect(
          tablet.peers.configurations.single,
          const WebRtcIceConfiguration.none(),
        );
        expect(technician.answers, [testLocalAnswerSdp]);
        final asked = (await _iceSince(mark)).single;
        expect(asked['status'], 200);
        expect(asked['session'], id);
        expect(asked['ttlSeconds'], isNull);

        tablet.peers.last.pushLocalCandidate(localCandidate('candidate:host'));
        await _until(
          () => technician.candidates.isNotEmpty,
          'candidate relayed',
        );
        expect(technician.candidates, ['candidate:host']);

        // The assistance goes on to ACTIVE as before.
        tablet.peers.last.pushConnectionState(WebRtcConnectionState.connected);
        await _ok(
          'POST',
          '/remote-sessions/$id/activate',
          bearer: technician.token,
        );
        await _until(
          () => tablet.remoteSession.state is RemoteSessionActive,
          'ACTIVE',
        );
      });

      test('B. with STUN only there are no credentials', () async {
        await scene(stun: true);
        final id = await startSession();
        await technician.offer(id);
        await _until(() => technician.answers.isNotEmpty, 'answer relayed');

        final server = tablet.peers.configurations.single.iceServers.single;
        expect(server.urls.single, startsWith('stun:'));
        expect(server.username, isNull);
        expect(server.credential, isNull);
      });

      test(
        'C–F, K. with TURN: coturn accepts what the peer was given, over UDP '
        'and TCP, and nothing else',
        () async {
          await scene(stun: true, turn: ['udp', 'tcp']);
          final printed = <String>[];
          final id = await startSession();
          await runZoned(
            () async {
              await technician.offer(id);
              await _until(
                () => technician.answers.isNotEmpty,
                'answer relayed',
              );
            },
            zoneSpecification: ZoneSpecification(
              print: (_, _, _, line) => printed.add(line),
            ),
          );

          final configuration = tablet.peers.configurations.single;
          final turn = turnOf(configuration);
          expect(configuration.transportPolicy, WebRtcIceTransportPolicy.all);
          expect(
            [for (final url in turn.urls) url.split('?').last],
            ['transport=udp', 'transport=tcp'],
          );
          expect(turn.username, endsWith(':device-$id'));

          expect(
            (await _coturn(turn))['accepted'],
            isTrue,
            reason: 'C, E: UDP',
          );
          expect(
            (await _coturn(turn, transport: 'tcp'))['accepted'],
            isTrue,
            reason: 'D, E: TCP',
          );
          // F. One character of the password, and another session's username.
          final wrong = turn.credential!.startsWith('A')
              ? 'B${turn.credential!.substring(1)}'
              : 'A${turn.credential!.substring(1)}';
          expect((await _coturn(turn, credential: wrong))['accepted'], isFalse);
          expect(
            (await _coturn(
              turn,
              username: turn.username!.replaceFirst('device', 'technician'),
            ))['accepted'],
            isFalse,
          );

          // K. Neither the tablet's logs nor the relay's carry them.
          final everything = [
            ...tablet.log,
            ...printed,
            jsonEncode(await _relayEvents()),
          ].join('\n');
          expect(everything, contains('2 TURN (udp, tcp)'));
          expect(everything, isNot(contains(turn.credential!)));
          expect(everything, isNot(contains(turn.username!)));
        },
      );

      test('J. a reconnection: the recovery offer gets its own credentials, '
          'after the authority is confirmed', () async {
        await scene(turn: ['udp']);
        final id = await startSession();
        await technician.offer(id);
        await _until(() => technician.answers.length == 1, 'first answer');
        tablet.peers.last.pushConnectionState(WebRtcConnectionState.connected);
        final first = turnOf(tablet.peers.configurations.single);

        final mark = await _mark();
        await _fault({'cutMs': 2500});
        await _until(() => !tablet.isConfirmed, 'authority suspended');
        await _until(
          () => tablet.isConfirmed && tablet.signaling.state is SignalingJoined,
          'recovered',
        );
        expect(await _iceSince(mark), isEmpty, reason: 'nothing asked yet');

        // A second later so that the expiry in the username is another one.
        await Future<void>.delayed(const Duration(seconds: 1));
        await technician.offer(id);
        await _until(() => technician.answers.length == 2, 'second answer');
        final second = turnOf(tablet.peers.configurations.last);
        expect(second.username, isNot(first.username));
        expect((await _coturn(second))['accepted'], isTrue);
        expect(await _iceSince(mark), hasLength(1));
        expect(tablet.peers.created.first.isClosed, isTrue);
      });

      test('a 503 is asked again and the offer still answered', () async {
        await scene(turn: ['udp']);
        final id = await startSession();
        final mark = await _mark();
        await _fault({'failNextIce': 2});
        final started = DateTime.now();
        await technician.offer(id);
        await _until(() => technician.answers.isNotEmpty, 'answer relayed');

        expect(
          [for (final it in await _iceSince(mark)) it['status']],
          [503, 503, 200],
        );
        expect(
          DateTime.now().difference(started),
          lessThan(const Duration(seconds: 10)),
          reason: "within the console's recovery deadline",
        );
        expect(
          turnOf(tablet.peers.configurations.single).credential,
          isNotNull,
        );
      });

      test('a failure that lasts leaves the offer unanswered: no connection '
          'without the servers', () async {
        await scene(turn: ['udp']);
        final id = await startSession();
        await _fault({'failNextIce': 100});
        addTearDown(() => _fault({'failNextIce': 0}));
        await technician.offer(id);
        await _until(
          () => tablet.webRtc.state is WebRtcFailed,
          'given up',
          timeout: const Duration(seconds: 12),
        );
        expect(tablet.peers.createCount, 0);
        expect(technician.answers, isEmpty);
        expect(tablet.isConfirmed, isTrue);

        await _fault({'failNextIce': 0});
        await technician.offer(id);
        await _until(() => technician.answers.isNotEmpty, 'the next one');
      });

      test('a real 429 waits what the backend says', () async {
        await scene(turn: ['udp']);
        final id = await startSession();
        // The tablet's own allowance, spent by someone holding its token.
        final token = tablet.tokenStore.token!;
        var refused = false;
        for (var i = 0; i < 40 && !refused; i++) {
          final (status, body) = await _call(
            'GET',
            '$_backend/device/remote-sessions/$id/ice-config',
            bearer: token,
          );
          refused = status == 429;
          if (refused) {
            expect((body! as Map)['code'], 'ICE_CONFIG_RATE_LIMITED');
          }
        }
        expect(refused, isTrue);
        final mark = await _mark();
        await technician.offer(id);
        await _until(() => technician.answers.isNotEmpty, 'answer relayed');

        final asked = await _iceSince(mark);
        expect(asked.first['status'], 429);
        expect(asked.first['code'], 'ICE_CONFIG_RATE_LIMITED');
        expect(asked.last['status'], 200);
        final waited = (asked[1]['ms'] as int) - (asked.first['ms'] as int);
        expect(
          waited,
          greaterThanOrEqualTo(
            (asked.first['retryAfterSeconds'] as int) * 1000,
          ),
        );
      });

      test('an expired Device JWT is renewed on the way', () async {
        await scene(turn: ['udp'], env: {'DEVICE_JWT_EXPIRES_IN': '20s'});
        final id = await startSession();
        final token = tablet.tokenStore.token;
        await Future<void>.delayed(const Duration(seconds: 21));
        final mark = await _mark();
        await technician.offer(id);
        await _until(() => technician.answers.isNotEmpty, 'answer relayed');

        expect(
          [for (final it in await _iceSince(mark)) it['status']],
          [401, 200],
        );
        expect(tablet.tokenStore.token, isNot(token));
      });

      test('H. deactivated before anything was issued: 401, no peer', () async {
        await scene(turn: ['udp']);
        final id = await startSession();
        final mark = await _mark();
        await _fault({'holdIceRequestMs': 1500});
        await technician.offer(id);
        await _until(() => tablet.webRtc.state is WebRtcPreparing, 'asking');
        await _ok(
          'PATCH',
          '/devices/$deviceId',
          bearer: adminToken,
          body: {'isActive': false},
        );
        await _until(() => !tablet.tokenStore.hasToken, 'authorisation gone');
        await Future<void>.delayed(const Duration(seconds: 2));

        expect(tablet.peers.createCount, 0);
        expect(technician.answers, isEmpty);
        expect(tablet.webRtc.state, isA<WebRtcIdle>());
        // The request was cut, or answered 401: never credentials.
        expect([
          for (final it in await _iceSince(mark)) it['status'],
        ], everyElement(isNot(200)));
      });

      test('H. deactivated after they were issued: they arrive, and are not '
          'used', () async {
        await scene(turn: ['udp']);
        final id = await startSession();
        final mark = await _mark();
        await _fault({'holdIceMs': 1500});
        await technician.offer(id);
        await _until(() => tablet.webRtc.state is WebRtcPreparing, 'asking');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await _ok(
          'PATCH',
          '/devices/$deviceId',
          bearer: adminToken,
          body: {'isActive': false},
        );
        await _until(() => !tablet.tokenStore.hasToken, 'authorisation gone');
        await _until(
          () async => (await _iceSince(mark)).isNotEmpty,
          'the answer left the backend',
        );

        expect((await _iceSince(mark)).single['status'], 200);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(tablet.peers.createCount, 0);
        expect(technician.answers, isEmpty);
      });

      test(
        'I. the session closed while asking: 409 or nothing, and no peer',
        () async {
          await scene(turn: ['udp']);
          final id = await startSession();
          await _fault({'holdIceRequestMs': 1000});
          await technician.offer(id);
          await _until(() => tablet.webRtc.state is WebRtcPreparing, 'asking');
          await closeFromConsole(id);
          await _until(
            () => tablet.remoteSession.state is! RemoteSessionLive,
            'session over',
          );
          await Future<void>.delayed(const Duration(seconds: 2));

          expect(tablet.peers.createCount, 0);
          expect(technician.answers, isEmpty);
          expect(tablet.webRtc.state, isA<WebRtcIdle>());
          final (status, _) = await _call(
            'GET',
            '$_backend/device/remote-sessions/$id/ice-config',
            bearer: tablet.tokenStore.token,
          );
          expect(status, 409, reason: 'what the tablet would be told now');
        },
      );

      test(
        'G. a credential that expired is refused by coturn, and the recovery '
        'of the same session gets one it accepts',
        () async {
          await scene(turn: ['udp', 'tcp'], ttlSeconds: 300);
          final id = await startSession();
          await technician.offer(id);
          await _until(() => technician.answers.length == 1, 'first answer');
          tablet.peers.last.pushConnectionState(
            WebRtcConnectionState.connected,
          );
          await _ok(
            'POST',
            '/remote-sessions/$id/activate',
            bearer: technician.token,
          );
          final first = turnOf(tablet.peers.configurations.single);
          expect((await _coturn(first))['accepted'], isTrue);
          final mark = await _mark();

          await Future<void>.delayed(const Duration(seconds: 310));

          expect(await _iceSince(mark), isEmpty, reason: 'no polling');
          expect(
            tablet.peers.last.isClosed,
            isFalse,
            reason: 'nothing torn down',
          );
          expect((await _coturn(first))['accepted'], isFalse);

          await technician.offer(id);
          await _until(() => technician.answers.length == 2, 'second answer');
          final second = turnOf(tablet.peers.configurations.last);
          expect((await _coturn(second))['accepted'], isTrue);
          expect((await _coturn(second, transport: 'tcp'))['accepted'], isTrue);
        },
        skip: _env['ICE_REAL_EXPIRY'] == null,
      );
    },
  );
}
