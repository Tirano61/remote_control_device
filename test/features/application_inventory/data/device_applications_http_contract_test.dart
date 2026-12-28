import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/application_inventory/data/datasources/device_applications_remote_data_source.dart';
import 'package:remote_control_device/features/application_inventory/data/repositories/device_applications_repository_impl.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';

import '../../../fakes/application_inventory_fakes.dart';
import '../../../fakes/device_fakes.dart';

/// One scripted HTTP reply: a status and a JSON body, or a transport error.
class _Reply {
  const _Reply(this.statusCode, [this.body = const {}]) : error = null;
  const _Reply.error(DioExceptionType this.error)
    : statusCode = 0,
      body = const {};

  final int statusCode;
  final Object body;
  final DioExceptionType? error;
}

/// Replays scripted replies and records exactly what went on the wire.
class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.replies);

  final List<_Reply> replies;
  final List<RequestOptions> requests = [];

  /// When set, every request waits for it — to act while one is on the wire.
  Completer<void>? gate;
  int _served = 0;

  RequestOptions get last => requests.last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    await gate?.future;
    final reply = replies[_served.clamp(0, replies.length - 1)];
    _served++;
    if (reply.error case final type?) {
      throw DioException(requestOptions: options, type: type);
    }
    return ResponseBody.fromString(
      jsonEncode(reply.body),
      reply.statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  const config = AppConfig(backendBaseUrl: 'http://backend.test:3000');

  late _RecordingAdapter adapter;
  late InMemoryDeviceTokenStore tokenStore;
  late FakeDeviceCredentialsStorage storage;
  late FakeDeviceAuthRepository authRepository;
  late DeviceCredentialRevocation revocation;
  late List<void> revocations;
  late DeviceApplicationsRepositoryImpl repository;

  void build(List<_Reply> replies, {bool withToken = true}) {
    adapter = _RecordingAdapter(replies);
    tokenStore = InMemoryDeviceTokenStore();
    if (withToken) tokenStore.save(testDeviceJwt);
    storage = FakeDeviceCredentialsStorage(testCredentials);
    authRepository = FakeDeviceAuthRepository(
      loginResult: const Ok(testRenewedSession),
      tokenStore: tokenStore,
    );
    revocation = DeviceCredentialRevocation();
    revocations = [];
    revocation.revocations.listen(revocations.add);

    final apiClient = ApiClient(config: config, tokenStore: tokenStore)
      ..dio.httpClientAdapter = adapter;
    repository = DeviceApplicationsRepositoryImpl(
      remoteDataSource: DeviceApplicationsRemoteDataSourceImpl(apiClient),
      authenticatedRequest: AuthenticatedDeviceRequest(
        renewDeviceToken: RenewDeviceToken(
          loadDeviceCredentials: LoadDeviceCredentials(storage),
          authenticateDevice: AuthenticateDevice(authRepository),
        ),
        revocation: revocation,
      ),
      tokenStore: tokenStore,
    );
  }

  tearDown(() async => revocation.dispose());

  /// Lets the Dio pipeline run until [condition] holds.
  Future<void> until(bool Function() condition) async {
    for (var i = 0; i < 200 && !condition(); i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(condition(), isTrue, reason: 'never reached');
  }

  final inventory = ApplicationInventory.fromChecks([
    jaguar(),
    const ApplicationInstalled(remotoId),
    const ApplicationNotDetected(yaguarId),
  ])!;
  const applied = _Reply(200, {
    'applied': true,
    'reportedAt': '2026-12-23T15:04:12.345Z',
  });

  test('PUT /device/applications with the Device JWT and only the contract\'s '
      'keys', () async {
    build([applied]);
    expect(
      await repository.report(inventory),
      const InventoryProcessed(applied: true),
    );
    expect(adapter.last.method, 'PUT');
    expect(adapter.last.path, '/device/applications');
    expect(adapter.last.headers['Authorization'], 'Bearer $testDeviceJwt');
    expect(adapter.last.data, {
      'applications': [
        {
          'packageId': jaguarId,
          'installed': true,
          'versionName': '3.4.1',
          'versionCode': '18',
        },
        // Installed with an unknown version, and not installed.
        {'packageId': remotoId, 'installed': true},
        {'packageId': yaguarId, 'installed': false},
      ],
    });
  });

  test('applied: false is processed, not an error', () async {
    build([const _Reply(200, {'applied': false})]);
    expect(
      await repository.report(inventory),
      const InventoryProcessed(applied: false),
    );
  });

  test('a 200 that is not the backend\'s proves nothing', () async {
    build([const _Reply(200, {'ok': true})]);
    expect(
      await repository.report(inventory),
      const InventoryFailed(ServerFailure()),
    );
  });

  test('400 with the code: the unknown packages, only those that were sent',
      () async {
    build([
      const _Reply(400, {
        'statusCode': 400,
        'code': 'DEVICE_APPLICATIONS_UNKNOWN_PACKAGE',
        'unknownPackageIds': [yaguarId, 'something else', 7],
      }),
    ]);
    expect(
      await repository.report(inventory),
      const InventoryPackagesUnknown([yaguarId]),
    );
    expect(adapter.requests, hasLength(1));
  });

  test('400 without the code is a validation failure', () async {
    build([const _Reply(400, {'statusCode': 400})]);
    expect(
      await repository.report(inventory),
      const InventoryFailed(ValidationFailure()),
    );
  });

  test('429 with the code: its wait, or a minute if there is none', () async {
    const code = 'DEVICE_APPLICATIONS_RATE_LIMITED';
    build([const _Reply(429, {'code': code, 'retryAfterSeconds': 6})]);
    expect(
      await repository.report(inventory),
      const InventoryRateLimited(Duration(seconds: 6)),
    );
    build([const _Reply(429, {'code': code})]);
    expect(
      await repository.report(inventory),
      const InventoryRateLimited(Duration(seconds: 60)),
    );
  });

  test('429 without the code comes from something in between', () async {
    build([const _Reply(429)]);
    expect(
      await repository.report(inventory),
      const InventoryFailed(ServerFailure()),
    );
  });

  test('401: one renewal, and the same inventory with the new token', () async {
    build([const _Reply(401), applied]);
    expect(
      await repository.report(inventory),
      const InventoryProcessed(applied: true),
    );
    expect(authRepository.loginCount, 1);
    expect(adapter.requests, hasLength(2));
    expect(
      adapter.last.headers['Authorization'],
      'Bearer ${testRenewedSession.token}',
    );
    expect(adapter.last.data, adapter.requests.first.data);
  });

  test('401 again: no loop', () async {
    build([const _Reply(401)]);
    expect(
      await repository.report(inventory),
      const InventoryFailed(AuthFailure()),
    );
    expect(adapter.requests, hasLength(2));
    expect(revocations, isEmpty);
  });

  test('401 and the credential rejected: reported once', () async {
    build([const _Reply(401)]);
    authRepository.loginResult = loginRejected;
    expect(
      await repository.report(inventory),
      const InventoryFailed(CredentialRejectedFailure()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(revocations, hasLength(1));
  });

  test('a timeout, a lost connection and a 5xx are failures to retry',
      () async {
    for (final type in [
      DioExceptionType.receiveTimeout,
      DioExceptionType.connectionError,
    ]) {
      build([_Reply.error(type)]);
      expect(
        await repository.report(inventory),
        const InventoryFailed(NetworkFailure()),
      );
    }
    build([const _Reply(503)]);
    final outcome = await repository.report(inventory) as InventoryFailed;
    expect((outcome.failure as ServerFailure).statusCode, 503);
  });

  test('without a Device JWT nothing is sent and no login is started',
      () async {
    build([applied], withToken: false);
    expect(await repository.report(inventory), const InventoryNotSent());
    expect(adapter.requests, isEmpty);
    expect(authRepository.loginCount, 0);
  });

  test('authorisation withdrawn during the renewal: not sent again', () async {
    build([const _Reply(401), applied]);
    authRepository.loginGate = Completer<void>();
    final outcome = repository.report(inventory);
    await until(() => authRepository.loginCount == 1);
    tokenStore
      ..clear()
      ..save('a.newer.session');
    authRepository.loginGate!.complete();
    expect(await outcome, const InventoryNotSent());
    expect(adapter.requests, hasLength(1));
  });
}
