// Prompt 48: diagnostics end to end with real HTTP, against a real
// remote_control_backend (with Prompt 41) on a disposable PostgreSQL, through
// tool/realtime_harness/fault_relay.js:
//
//   this test --HTTP/Socket.IO--> relay 127.0.0.1:3010 --> backend 127.0.0.1:3200
//
// Real ApiClient, DeviceAuthRepositoryImpl, AuthenticatedDeviceRequest,
// DeviceDiagnosticsRepositoryImpl, SocketIoDeviceRealtimeClient, session and
// realtime blocs, DeviceRealtimeCoordinator, DiagnosticsCoordinator and
// DiagnosticsReporter. Only two things are not the tablet's: the battery
// readings (simulated values pushed by the test: there is no battery on the
// host) and the app version (fixed: there is no installed APK on the host).
// Both are read from the real platform on the tablet; see
// docs/diagnostics/DIAGNOSTICS.md, "Validation".
//
// It creates and enrolls a device of its own through the admin API. Run it
// only against a disposable backend: it deactivates that device at the end.
//
// Skipped unless DIAGNOSTICS_HARNESS is set:
//
//   DIAGNOSTICS_HARNESS=1
//   DIAGNOSTICS_ADMIN_EMAIL, DIAGNOSTICS_ADMIN_PASSWORD   the isolated admin
//   DIAGNOSTICS_RELAY   (http://127.0.0.1:3010)   what the client talks to
//   DIAGNOSTICS_BACKEND (http://127.0.0.1:3200)   what the test talks to
//   DIAGNOSTICS_CTL     (http://127.0.0.1:3011)
//   DIAGNOSTICS_JWT_TTL_S   the backend's DEVICE_JWT_EXPIRES_IN, in seconds (45)
@Timeout(Duration(minutes: 6))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/device_realtime_coordinator.dart';
import 'package:remote_control_device/app/diagnostics_coordinator.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_login_events.dart';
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
import 'package:remote_control_device/features/diagnostics/data/datasources/device_diagnostics_remote_data_source.dart';
import 'package:remote_control_device/features/diagnostics/data/repositories/device_diagnostics_repository_impl.dart';
import 'package:remote_control_device/features/diagnostics/domain/diagnostics_reporter.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/usecases/publish_device_diagnostics.dart';

import '../fakes/device_fakes.dart';
import '../fakes/diagnostics_fakes.dart';

final Map<String, String> _env = Platform.environment;
final bool _enabled = _env['DIAGNOSTICS_HARNESS'] != null;
final String _relay = _env['DIAGNOSTICS_RELAY'] ?? 'http://127.0.0.1:3010';
// The backend itself, for the test's own calls (admin reads, enrollment, the
// burst that empties the rate limit): they must not pass through a cut relay,
// nor show up in its log as if the client had made them.
final String _backend =
    _env['DIAGNOSTICS_BACKEND'] ?? 'http://127.0.0.1:3200';
final String _ctl = _env['DIAGNOSTICS_CTL'] ?? 'http://127.0.0.1:3011';
final int _jwtTtlSeconds = int.parse(_env['DIAGNOSTICS_JWT_TTL_S'] ?? '45');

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

Future<List<Map<String, dynamic>>> _relayEvents() async {
  final (_, json) = await _call('GET', '$_ctl/log');
  return ((json! as Map)['events'] as List).cast<Map<String, dynamic>>();
}

Future<void> _ctlCommand(Map<String, Object?> command) async =>
    _call('POST', '$_ctl/ctl', body: command);

/// The relay's diagnostics entries after the [from]-th event.
Future<List<Map<String, dynamic>>> _diagnosticsSince(int from) async => [
  for (final event in (await _relayEvents()).skip(from))
    if (event['ev'] == 'diagnostics') event,
];

Future<int> _relayMark() async => (await _relayEvents()).length;

Future<void> _until(
  Future<bool> Function() condition, {
  Duration timeout = const Duration(seconds: 20),
  String reason = '',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  fail('timed out: $reason');
}

/// What a real tablet runs, with the policy's numbers shrunk so the run takes
/// minutes, not hours. Every rule is the same.
class _Rig {
  _Rig(DeviceCredentials credentials) {
    final config = AppConfig(
      backendBaseUrl: _relay,
      realtimeConnectTimeout: const Duration(seconds: 3),
      realtimeReconnectionDelay: const Duration(milliseconds: 300),
      realtimeReconnectionDelayMax: const Duration(seconds: 1),
      realtimeReauthRetryDelay: const Duration(seconds: 1),
      realtimeRecoveryBackoff: const [
        Duration(seconds: 1),
        Duration(seconds: 2),
      ],
      realtimeStableConnectionPeriod: const Duration(seconds: 2),
    );
    final storage = FakeDeviceCredentialsStorage(credentials);
    final api = ApiClient(config: config, tokenStore: tokenStore);
    final authRepository = DeviceAuthRepositoryImpl(
      remoteDataSource: DeviceAuthRemoteDataSourceImpl(api),
      tokenStore: tokenStore,
      loginEvents: loginEvents,
    );
    final load = LoadDeviceCredentials(storage);
    final authenticate = AuthenticateDevice(authRepository);
    final renew = RenewDeviceToken(
      loadDeviceCredentials: load,
      authenticateDevice: authenticate,
    );
    session = DeviceSessionBloc(
      loadDeviceCredentials: load,
      authenticateDevice: authenticate,
      checkDeviceStatus: CheckDeviceStatus(authRepository),
      suspendDeviceAuthorization: SuspendDeviceAuthorization(authRepository),
      retryBackoff: const [Duration(seconds: 1)],
    );
    realtime = DeviceRealtimeBloc(
      client: SocketIoDeviceRealtimeClient(config: config),
      tokenStore: tokenStore,
      renewDeviceToken: renew,
      reauthRetryDelay: config.realtimeReauthRetryDelay,
      recoveryBackoff: config.realtimeRecoveryBackoff,
      stableConnectionPeriod: config.realtimeStableConnectionPeriod,
    );
    realtimeCoordinator = DeviceRealtimeCoordinator(
      sessionBloc: session,
      realtimeBloc: realtime,
      credentialRevocation: revocation,
    )..start();
    diagnosticsCoordinator = DiagnosticsCoordinator(
      sessionBloc: session,
      realtimeBloc: realtime,
      loginEvents: loginEvents,
      reporter: DiagnosticsReporter(
        publish: PublishDeviceDiagnostics(
          appBuild: FakeAppBuildSource(
            const AppBuildInfo(version: '1.4.8-host', buildNumber: '48'),
          ),
          repository: DeviceDiagnosticsRepositoryImpl(
            remoteDataSource: DeviceDiagnosticsRemoteDataSourceImpl(api),
            authenticatedRequest: AuthenticatedDeviceRequest(
              renewDeviceToken: renew,
              revocation: revocation,
            ),
            tokenStore: tokenStore,
          ),
        ),
        batteryMonitor: battery,
        policy: const DiagnosticsReportingPolicy(
          settleDelay: Duration(milliseconds: 500),
          minimumInterval: Duration(seconds: 2),
          retryBackoff: [Duration(seconds: 2), Duration(seconds: 3)],
        ),
        log: log.add,
      ),
    )..start();
  }

  final tokenStore = InMemoryDeviceTokenStore();
  final revocation = DeviceCredentialRevocation();
  final loginEvents = DeviceLoginEvents();
  final battery = FakeBatteryMonitor(
    const BatteryReading(level: 78, status: BatteryChargeStatus.discharging),
  );
  final List<String> log = [];
  late final DeviceSessionBloc session;
  late final DeviceRealtimeBloc realtime;
  late final DeviceRealtimeCoordinator realtimeCoordinator;
  late final DiagnosticsCoordinator diagnosticsCoordinator;

  Future<void> dispose() async {
    await diagnosticsCoordinator.dispose();
    await realtimeCoordinator.dispose();
    await realtime.close();
    await session.close();
    await revocation.dispose();
    await loginEvents.dispose();
    await battery.close();
  }
}

void main() {
  late String adminToken;
  late String deviceId;
  late DeviceCredentials credentials;
  late _Rig rig;

  Future<Map<String, dynamic>> device() =>
      _ok('GET', '/devices/$deviceId', bearer: adminToken);

  Future<Map<String, dynamic>?> stored() async =>
      (await device())['diagnostics'] as Map<String, dynamic>?;

  setUpAll(() async {
    if (!_enabled) return;
    adminToken = (await _ok(
      'POST',
      '/auth/login',
      body: {
        'email': _env['DIAGNOSTICS_ADMIN_EMAIL'],
        'password': _env['DIAGNOSTICS_ADMIN_PASSWORD'],
      },
    ))['token'] as String;
    final created = await _ok(
      'POST',
      '/devices',
      bearer: adminToken,
      body: {'name': 'P48 host isolated'},
    );
    deviceId = created['id'] as String;
    final enrollment = await _ok(
      'POST',
      '/devices/$deviceId/enrollment',
      bearer: adminToken,
    );
    final activation = await _ok(
      'POST',
      '/device-enrollment/activate',
      body: {
        'publicId': created['publicId'],
        'code': enrollment['enrollmentCode'],
        'appVersion': '1.0.0',
      },
    );
    credentials = DeviceCredentials(
      deviceId: activation['deviceId'] as String,
      deviceSecret: activation['deviceSecret'] as String,
    );
    expect((await device())['diagnostics'], isNull, reason: 'never published');
    rig = _Rig(credentials);
  });

  tearDownAll(() async {
    if (!_enabled) return;
    await rig.dispose();
    _http.close(force: true);
  });

  group('Prompt 48 against the isolated backend', skip: !_enabled, () {
    late Map<String, dynamic> presenceBefore;

    test('A-D, K. first publication after authentication, stored as sent; '
        'presence untouched', () async {
      final mark = await _relayMark();
      rig.session.add(const DeviceSessionStarted());
      await _until(
        () async => rig.session.state is DeviceSessionReady,
        reason: 'READY',
      );
      await _until(
        () async => rig.realtime.state is DeviceRealtimeConnected,
        reason: 'socket',
      );
      await _until(() async => (await device())['isOnline'] == true,
          reason: 'ONLINE');
      presenceBefore = await device();

      await _until(
        () async => (await _diagnosticsSince(mark)).isNotEmpty,
        reason: 'first publication',
      );
      final sent = (await _diagnosticsSince(mark)).single;
      expect(sent['status'], 200);
      expect(sent['applied'], isTrue);
      expect(sent['sent'], {
        'appVersion': '1.4.8-host',
        'appBuildNumber': '48',
        'batteryLevel': 78,
        'isCharging': false,
      });

      final diagnostics = (await stored())!;
      expect(diagnostics['appVersion'], '1.4.8-host');
      expect(diagnostics['appBuildNumber'], '48');
      expect(diagnostics['batteryLevel'], 78);
      expect(diagnostics['isCharging'], isFalse);
      expect(diagnostics['reportedAt'], isA<String>());

      final after = await device();
      for (final field in [
        'isOnline',
        'lastConnectedAt',
        'lastDisconnectedAt',
        'updatedAt',
        'appVersion',
        'isActive',
      ]) {
        expect(after[field], presenceBefore[field], reason: field);
      }
      expect(after['appVersion'], '1.0.0',
          reason: 'the declared version is a different field');
    });

    test('D-E. charging and a 5-point change are published; a smaller step '
        'is not', () async {
      var mark = await _relayMark();
      await rig.battery.report(
        const BatteryReading(level: 78, status: BatteryChargeStatus.charging),
      );
      await _until(() async => (await stored())!['isCharging'] == true,
          reason: 'charging stored');

      await rig.battery.report(
        const BatteryReading(level: 81, status: BatteryChargeStatus.charging),
      );
      await Future<void>.delayed(const Duration(seconds: 4));
      expect((await stored())!['batteryLevel'], 78, reason: '3 points');

      await rig.battery.report(
        const BatteryReading(level: 83, status: BatteryChargeStatus.charging),
      );
      await _until(() async => (await stored())!['batteryLevel'] == 83,
          reason: '5 points stored');
      final published = await _diagnosticsSince(mark);
      expect(published, hasLength(2));
      expect(published.every((e) => e['status'] == 200), isTrue);
      mark = await _relayMark();
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(await _diagnosticsSince(mark), isEmpty, reason: 'nothing more');
    });

    test('F. network cut: the publication fails, is kept, and goes once the '
        'socket is back', () async {
      final mark = await _relayMark();
      await _ctlCommand({'cutMs': 6000});
      await rig.battery.report(
        const BatteryReading(level: 60, status: BatteryChargeStatus.discharging),
      );
      await Future<void>.delayed(const Duration(seconds: 3));
      expect((await stored())!['batteryLevel'], isNot(60));

      await _until(
        () async => (await stored())!['batteryLevel'] == 60,
        timeout: const Duration(seconds: 30),
        reason: 'published after the cut',
      );
      final events = (await _relayEvents()).skip(mark).toList();
      final published = [
        for (final e in events)
          if (e['ev'] == 'diagnostics') e,
      ];
      expect(published.where((e) => e['status'] == 200), hasLength(1));
      expect(published.last['sent'], containsPair('batteryLevel', 60));
      // The socket was replaced, and the publication left after it.
      final handshake = events.indexWhere((e) => e['ev'] == 'handshake');
      expect(handshake, greaterThanOrEqualTo(0), reason: 'a new socket');
      expect(events.indexOf(published.last), greaterThan(handshake));
      expect(rig.realtime.state, isA<DeviceRealtimeConnected>());
      expect(rig.log.any((l) => l.contains('NetworkFailure')), isTrue,
          reason: 'the attempt during the cut failed: ${rig.log}');
    });

    test('G. 429 from the backend: the wait it asks for, then the latest '
        'reading', () async {
      // Empty the backend's bucket (10, then one every 6 s) as this device,
      // with a Device JWT of its own: the rig's may be about to expire.
      final token = (await _ok(
        'POST',
        '/device-auth/login',
        body: {
          'deviceId': credentials.deviceId,
          'deviceSecret': credentials.deviceSecret,
        },
      ))['token'] as String;
      // A token bucket refills continuously: a single burst can leave 0.9 of
      // a token, back to 1 a fraction of a second later. So the burst keeps
      // going — one publication every 100 ms takes every token as it comes
      // back — until the client has been refused, and then stops.
      var bursting = true;
      var limited = false;
      final burst = () async {
        while (bursting) {
          final (status, _) = await _call(
            'POST',
            '$_backend/device/diagnostics',
            bearer: token,
            body: {'batteryLevel': 60, 'isCharging': false},
          );
          limited = limited || status == 429;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }();
      await _until(() async => limited, reason: 'the bucket ran out');

      final mark = await _relayMark();
      await rig.battery.report(
        const BatteryReading(level: 50, status: BatteryChargeStatus.discharging),
      );
      await _until(
        () async =>
            (await _diagnosticsSince(mark)).any((e) => e['status'] == 429),
        reason: 'the client refused',
      );
      bursting = false;
      await burst;
      await _until(
        () async => (await stored())!['batteryLevel'] == 50,
        timeout: const Duration(seconds: 40),
        reason: 'published after the wait',
      );
      final published = await _diagnosticsSince(mark);
      final refused = published.where((e) => e['status'] == 429).toList();
      expect(refused, isNotEmpty);
      expect(refused.first['code'], 'DEVICE_DIAGNOSTICS_RATE_LIMITED');
      expect(refused.first['retryAfterSeconds'], greaterThanOrEqualTo(1));
      expect(published.last['status'], 200);
      expect(rig.log.any((l) => l.startsWith('rate limited')), isTrue);
    });

    test('H. Device JWT expired: one renewal, the same publication repeated',
        () async {
      // Let the current Device JWT expire with nothing happening.
      await Future<void>.delayed(Duration(seconds: _jwtTtlSeconds + 5));
      final mark = await _relayMark();
      await rig.battery.report(
        const BatteryReading(level: 40, status: BatteryChargeStatus.discharging),
      );
      await _until(
        () async => (await stored())!['batteryLevel'] == 40,
        timeout: const Duration(seconds: 30),
        reason: 'published after the renewal',
      );
      final events = (await _relayEvents()).skip(mark).toList();
      final sequence = [
        for (final e in events)
          if (e['ev'] == 'diagnostics')
            'diagnostics ${e['status']}'
          else if (e['ev'] == 'http' && e['path'] == '/device-auth/login')
            'login ${e['status']}',
      ];
      expect(
        sequence.take(3).toList(),
        ['diagnostics 401', 'login 200', 'diagnostics 200'],
        reason: '$sequence',
      );
      final diagnostics =
          events.where((e) => e['ev'] == 'diagnostics').toList();
      expect(diagnostics[0]['sent'], diagnostics[1]['sent']);
      expect(diagnostics[0]['auth'], isNot(diagnostics[1]['auth']));
    });

    test('I. credential revoked (deactivated): nothing more is published',
        () async {
      await _ok(
        'PATCH',
        '/devices/$deviceId',
        bearer: adminToken,
        body: {'isActive': false},
      );
      await _until(
        () async => rig.session.state is DeviceSessionCredentialRefused,
        timeout: const Duration(seconds: 30),
        reason: 'the session withdraws',
      );
      expect(rig.battery.isWatching, isFalse);

      final mark = await _relayMark();
      await rig.battery.report(
        const BatteryReading(level: 20, status: BatteryChargeStatus.charging),
      );
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(await _diagnosticsSince(mark), isEmpty);
      expect((await stored())!['batteryLevel'], 40,
          reason: 'revocation keeps what was stored');
    });

    test('44. what the reporter logged carries no credential or token', () {
      expect(rig.log, isNotEmpty);
      for (final line in rig.log) {
        expect(line, isNot(contains(credentials.deviceSecret)));
        expect(line, isNot(contains(credentials.deviceId)));
        expect(line, isNot(contains('Bearer')));
        expect(line, isNot(contains('eyJ')), reason: 'a JWT');
      }
    });
  });
}
