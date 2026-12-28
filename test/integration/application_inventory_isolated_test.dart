// The application inventory end to end with real HTTP, against a real
// remote_control_backend on a disposable PostgreSQL.
//
// Real ApiClient, DeviceAuthRepositoryImpl, AuthenticatedDeviceRequest,
// DeviceApplicationsRepositoryImpl and ApplicationInventoryReporter. Not the
// tablet's: what is installed (simulated: there is no package manager on the
// host) and the network faults (an adapter around the real one).
//
// It creates and enrolls a device of its own through the admin API, and
// deactivates it at the end. Run it only against a disposable backend.
//
// Skipped unless INVENTORY_HARNESS is set:
//
//   INVENTORY_HARNESS=1
//   INVENTORY_BACKEND (http://127.0.0.1:3200)
//   INVENTORY_ADMIN_EMAIL, INVENTORY_ADMIN_PASSWORD   the isolated admin
//   INVENTORY_JWT_TTL_S   the backend's DEVICE_JWT_EXPIRES_IN, in seconds (20)
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/application_inventory/data/datasources/device_applications_remote_data_source.dart';
import 'package:remote_control_device/features/application_inventory/data/repositories/device_applications_repository_impl.dart';
import 'package:remote_control_device/features/application_inventory/domain/application_inventory_reporter.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/device_auth_repository_impl.dart';
import 'package:remote_control_device/features/device/domain/entities/device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';

import '../fakes/application_inventory_fakes.dart';
import '../fakes/device_fakes.dart';

final Map<String, String> _env = Platform.environment;
final bool _enabled = _env['INVENTORY_HARNESS'] != null;
final String _backend = _env['INVENTORY_BACKEND'] ?? 'http://127.0.0.1:3200';
final int _jwtTtlSeconds = int.parse(_env['INVENTORY_JWT_TTL_S'] ?? '20');

final HttpClient _http = HttpClient();

Future<dynamic> _call(
  String method,
  String path, {
  String? bearer,
  Object? body,
}) async {
  final request = await _http.openUrl(method, Uri.parse('$_backend$path'));
  request.headers.contentType = ContentType.json;
  if (bearer != null) request.headers.set('authorization', 'Bearer $bearer');
  if (body != null) request.write(jsonEncode(body));
  final response = await request.close();
  final text = await response.transform(utf8.decoder).join();
  if (response.statusCode >= 300) {
    throw StateError('$method $path → ${response.statusCode} $text');
  }
  return text.isEmpty ? null : jsonDecode(text);
}

/// The real adapter, with a network that can fail around it. Records method,
/// path and status.
class _FaultyNetwork implements HttpClientAdapter {
  final IOHttpClientAdapter _real = IOHttpClientAdapter();
  final List<String> log = [];

  /// Nothing reaches the backend.
  bool offline = false;

  /// The next inventory reaches the backend and its answer is lost.
  bool loseNextAnswer = false;

  List<String> get inventories =>
      log.where((line) => line.contains('/device/applications')).toList();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final name = '${options.method} ${options.path}';
    DioException lost() => DioException.connectionError(
      requestOptions: options,
      reason: 'simulated',
    );
    if (offline) {
      log.add('$name offline');
      throw lost();
    }
    final answer = await _real.fetch(options, requestStream, cancelFuture);
    if (loseNextAnswer && options.path == '/device/applications') {
      loseNextAnswer = false;
      await answer.stream.drain<void>();
      log.add('$name lost');
      throw lost();
    }
    log.add('$name ${answer.statusCode}');
    return answer;
  }

  @override
  void close({bool force = false}) => _real.close(force: force);
}

void main() {
  late String adminToken;
  late String deviceId;
  late DeviceCredentials credentials;
  late _FaultyNetwork network;
  late InMemoryDeviceTokenStore tokenStore;
  late DeviceLoginEvents loginEvents;
  late AuthenticateDevice authenticate;
  late DeviceApplicationsRepositoryImpl repository;
  late DeviceCredentialRevocation revocation;
  late FakeInstalledApplications tablet;
  late ApplicationInventoryReporter reporter;
  late List<String> log;

  /// What a technician sees: name → "state version (code)".
  Future<Map<String, String>> shown() async {
    final json =
        await _call('GET', '/devices/$deviceId/applications', bearer: adminToken)
            as Map<String, dynamic>;
    return {
      '': json['status'] as String,
      for (final app in json['applications'] as List)
        (app as Map)['name'] as String: app['state'] == 'INSTALLED'
            ? 'INSTALLED ${app['versionName']} (${app['versionCode']})'
            : app['state'] as String,
    };
  }

  Future<void> until(
    FutureOr<bool> Function() condition,
    String reason, {
    int seconds = 20,
  }) async {
    final deadline = DateTime.now().add(Duration(seconds: seconds));
    while (DateTime.now().isBefore(deadline)) {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('timed out: $reason\n${log.join('\n')}\n${network.log.join('\n')}');
  }

  setUpAll(() async {
    if (!_enabled) return;
    adminToken = (await _call(
      'POST',
      '/auth/login',
      body: {
        'email': _env['INVENTORY_ADMIN_EMAIL'],
        'password': _env['INVENTORY_ADMIN_PASSWORD'],
      },
    ))['token'] as String;
    final created = await _call(
      'POST',
      '/devices',
      bearer: adminToken,
      body: {'name': 'Inventory host isolated'},
    );
    deviceId = created['id'] as String;
    final enrollment = await _call(
      'POST',
      '/devices/$deviceId/enrollment',
      bearer: adminToken,
    );
    final activation = await _call(
      'POST',
      '/device-enrollment/activate',
      body: {
        'publicId': created['publicId'],
        'code': enrollment['enrollmentCode'],
      },
    );
    credentials = DeviceCredentials(
      deviceId: activation['deviceId'] as String,
      deviceSecret: activation['deviceSecret'] as String,
    );

    network = _FaultyNetwork();
    tokenStore = InMemoryDeviceTokenStore();
    loginEvents = DeviceLoginEvents();
    revocation = DeviceCredentialRevocation();
    final api = ApiClient(
      config: AppConfig(backendBaseUrl: _backend),
      tokenStore: tokenStore,
    )..dio.httpClientAdapter = network;
    authenticate = AuthenticateDevice(
      DeviceAuthRepositoryImpl(
        remoteDataSource: DeviceAuthRemoteDataSourceImpl(api),
        tokenStore: tokenStore,
        loginEvents: loginEvents,
      ),
    );
    repository = DeviceApplicationsRepositoryImpl(
      remoteDataSource: DeviceApplicationsRemoteDataSourceImpl(api),
      authenticatedRequest: AuthenticatedDeviceRequest(
        renewDeviceToken: RenewDeviceToken(
          loadDeviceCredentials: LoadDeviceCredentials(
            FakeDeviceCredentialsStorage(credentials),
          ),
          authenticateDevice: authenticate,
        ),
        revocation: revocation,
      ),
      tokenStore: tokenStore,
    );
    tablet = FakeInstalledApplications();
    log = [];
    reporter = ApplicationInventoryReporter(
      applications: tablet,
      repository: repository,
      policy: const InventoryReportingPolicy(
        settleDelay: Duration(milliseconds: 200),
        minimumInterval: Duration(seconds: 1),
        retryBackoff: [Duration(seconds: 1), Duration(seconds: 2)],
      ),
      log: log.add,
      warn: log.add,
    );
    loginEvents.logins.listen((_) => reporter.onLogin());
  });

  tearDownAll(() async {
    if (!_enabled) return;
    await reporter.close();
    await tablet.close();
    await loginEvents.dispose();
    await revocation.dispose();
    network.close(force: true);
    _http.close(force: true);
  });

  group('against the isolated backend', skip: !_enabled, () {
    test('first inventory: installed, not detected, and UNKNOWN for what this '
        'build does not check', () async {
      expect((await shown())[''], 'NEVER_REPORTED');
      await authenticate(credentials);
      reporter.start();
      await until(() => network.inventories.isNotEmpty, 'first inventory');
      expect(network.inventories, ['PUT /device/applications 200']);
      expect(await shown(), {
        '': 'REPORTED',
        'AgroPen Hook': 'UNKNOWN',
        'H1': 'UNKNOWN',
        'Jaguar': 'NOT_DETECTED',
        'Jaguar BLE': 'UNKNOWN',
        'Jaguar BT': 'INSTALLED 3.4.1 (18)',
        'Platos Tester': 'UNKNOWN',
        'ST Remoto': 'NOT_DETECTED',
        'ST7 Mixers': 'UNKNOWN',
        'X1': 'UNKNOWN',
      });
    });

    test('updated, installed without a usable version, removed', () async {
      await tablet.change([
        jaguar('3.5.0', '19'),
        // Android gives an empty name: the backend would refuse it as such.
        const ApplicationInstalled(remotoId, versionName: '', versionCode: '53'),
        const ApplicationNotDetected(yaguarId),
      ]);
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 3.5.0 (19)',
        'update',
      );
      expect((await shown())['ST Remoto'], 'INSTALLED null (53)');

      await tablet.change(
        tabletChecks(const ApplicationNotDetected(jaguarId)),
      );
      await until(
        () async => (await shown())['Jaguar BT'] == 'NOT_DETECTED',
        'removal',
      );
    });

    test('a query that fails leaves the stored inventory alone', () async {
      final before = await shown();
      final sent = network.inventories.length;
      await tablet.change([
        jaguar(),
        const ApplicationCheckFailed(remotoId),
        const ApplicationNotDetected(yaguarId),
      ]);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(network.inventories, hasLength(sent));
      expect(await shown(), before);
      tablet.checks = tabletChecks();
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 3.4.1 (18)',
        'recovered',
      );
    });

    test('offline: the retries run out, and the reconnection sends the latest',
        () async {
      network.offline = true;
      await tablet.change(tabletChecks(jaguar('4.0.0', '40')));
      await until(
        () => log.any((line) => line.contains('exhausted')),
        'exhausted',
      );
      expect((await shown())['Jaguar BT'], 'INSTALLED 3.4.1 (18)');
      network.offline = false;
      tablet.checks = tabletChecks(jaguar('4.0.1', '41'));
      reporter.onBackendReachable();
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 4.0.1 (41)',
        'after the cut',
      );
    });

    test('an answer lost after it was stored: the tablet going back to what it '
        'had does not leave the backend wrong', () async {
      network.loseNextAnswer = true;
      await tablet.change(tabletChecks(jaguar('5.0.0', '50')));
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 5.0.0 (50)',
        'stored although the answer was lost',
      );
      await tablet.change(tabletChecks(jaguar('4.0.1', '41')));
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 4.0.1 (41)',
        'corrected',
      );
    });

    test('an expired Device JWT: 401, one login, the same inventory', () async {
      await Future<void>.delayed(Duration(seconds: _jwtTtlSeconds + 2));
      final mark = network.log.length;
      await tablet.change(tabletChecks(jaguar('6.0.0', '60')));
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 6.0.0 (60)',
        'after the renewal',
      );
      expect(network.log.skip(mark), [
        'PUT /device/applications 401',
        'POST /device-auth/login 200',
        'PUT /device/applications 200',
      ]);
    });

    test('unknown package: refused whole, nothing stored, not resent; fixed '
        'at the next login', () async {
      final before = await shown();
      final sent = network.inventories.length;
      await tablet.change([
        ...tabletChecks(jaguar('7.0.0', '70')),
        const ApplicationInstalled('com.example.not_in_catalog'),
      ]);
      await until(
        () => log.any((line) => line.contains('com.example.not_in_catalog')),
        'the mismatch is logged',
      );
      reporter
        ..onAppResumed()
        ..onBackendReachable();
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(network.inventories.skip(sent), ['PUT /device/applications 400']);
      expect(await shown(), before);

      tablet.checks = tabletChecks(jaguar('7.0.0', '70'));
      await authenticate(credentials);
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 7.0.0 (70)',
        'after the login',
      );
    });

    test('every package this build checks is in the backend\'s catalog, and '
        'nothing of the catalog stays UNKNOWN', () async {
      final packageIds = RegExp(r'^\s*"([\w.]+)",\s*$', multiLine: true)
          .allMatches(
            File(
              'android/app/src/main/kotlin/com/example/remote_control_device/'
              'HookApplicationPackages.kt',
            ).readAsStringSync(),
          )
          .map((match) => match.group(1)!);
      await tablet.change([
        for (final packageId in packageIds)
          ApplicationInstalled(packageId, versionName: '1.0', versionCode: '1'),
      ]);
      await until(
        () async => (await shown())['X1'] == 'INSTALLED 1.0 (1)',
        'the whole list',
      );
      final applications = await shown()..remove('');
      expect(applications.values.toSet(), {'INSTALLED 1.0 (1)'});
      expect(applications, hasLength(packageIds.length));
    });

    test('429 from the backend: waited out, then the latest', () async {
      await authenticate(credentials);
      await Future<void>.delayed(const Duration(seconds: 2));
      final inventory = ApplicationInventory.fromChecks(tabletChecks())!;
      InventoryReport? limited;
      for (var i = 0; i < 40 && limited is! InventoryRateLimited; i++) {
        limited = await repository.report(inventory);
      }
      expect(limited, isA<InventoryRateLimited>());

      await tablet.change(tabletChecks(jaguar('8.0.0', '80')));
      await until(
        () => log.any((line) => line.startsWith('rate limited')),
        'the reporter is limited too',
      );
      await until(
        () async => (await shown())['Jaguar BT'] == 'INSTALLED 8.0.0 (80)',
        'after the wait',
      );
    });

    test('deactivated: refused, reported once, nothing stored', () async {
      final before = await shown();
      var revoked = 0;
      revocation.revocations.listen((_) => revoked++);
      await _call(
        'PATCH',
        '/devices/$deviceId',
        bearer: adminToken,
        body: {'isActive': false},
      );
      await tablet.change(tabletChecks(jaguar('9.0.0', '90')));
      await until(() => revoked == 1, 'rejection reported');
      reporter.onAppResumed();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(revoked, 1);
      expect(await shown(), before);

      for (final line in [...log, ...network.log]) {
        expect(line, isNot(contains(credentials.deviceSecret)));
        expect(line, isNot(contains(tokenStore.token ?? 'no token')));
      }
    });
  });
}
