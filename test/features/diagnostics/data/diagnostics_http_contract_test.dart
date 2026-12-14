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
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/diagnostics/data/datasources/device_diagnostics_remote_data_source.dart';
import 'package:remote_control_device/features/diagnostics/data/models/device_diagnostics_request_model.dart';
import 'package:remote_control_device/features/diagnostics/data/repositories/device_diagnostics_repository_impl.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';

import '../../../fakes/device_fakes.dart';
import '../../../fakes/diagnostics_fakes.dart';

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

Map<String, dynamic> receipt({bool applied = true}) => {
  'applied': applied,
  'diagnostics': {
    'appVersion': '1.4.0',
    'appBuildNumber': '42',
    'batteryLevel': 78,
    'isCharging': true,
    'reportedAt': '2026-12-11T13:45:00.000Z',
  },
};

const Map<String, dynamic> rateLimitedBody = {
  'statusCode': 429,
  'code': 'DEVICE_DIAGNOSTICS_RATE_LIMITED',
  'message': 'Too many diagnostics reports',
  'error': 'Too Many Requests',
  'retryAfterSeconds': 6,
};

final DeviceDiagnostics fullReading = DeviceDiagnostics.fromReadings(
  app: testAppBuild,
  battery: const BatteryReading(level: 78, status: BatteryChargeStatus.charging),
);

void main() {
  const config = AppConfig(backendBaseUrl: 'http://backend.test:3000');

  late _RecordingAdapter adapter;
  late InMemoryDeviceTokenStore tokenStore;
  late FakeDeviceCredentialsStorage storage;
  late FakeDeviceAuthRepository authRepository;
  late DeviceCredentialRevocation revocation;
  late List<void> revocations;
  late DeviceDiagnosticsRepositoryImpl repository;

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
    repository = DeviceDiagnosticsRepositoryImpl(
      remoteDataSource: DeviceDiagnosticsRemoteDataSourceImpl(apiClient),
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

  Map<String, dynamic> body(RequestOptions request) =>
      request.data as Map<String, dynamic>;

  group('12-14, 17. the request', () {
    test('POST /device/diagnostics with the Device JWT and the four readings',
        () async {
      build([_Reply(200, receipt())]);

      final outcome = await repository.publish(fullReading);

      expect(adapter.last.method, 'POST');
      expect(adapter.last.path, '/device/diagnostics');
      expect(adapter.last.headers['Authorization'], 'Bearer $testDeviceJwt');
      expect(body(adapter.last), {
        'appVersion': '1.4.0',
        'appBuildNumber': '42',
        'batteryLevel': 78,
        'isCharging': true,
      });
      // A string, never a JSON number.
      expect(body(adapter.last)['appBuildNumber'], isA<String>());
      expect(
        outcome,
        DiagnosticsPublished(sent: fullReading, applied: true),
      );
    });

    test('13. unknown readings are left out, not sent as null or 0', () async {
      build([_Reply(200, receipt())]);

      await repository.publish(
        DeviceDiagnostics.fromReadings(
          battery: const BatteryReading(status: BatteryChargeStatus.full),
        ),
      );

      expect(body(adapter.last), {'isCharging': false});
    });

    test('14. no identifier, secret, token or time in the body, the path or '
        'the query', () async {
      build([_Reply(200, receipt())]);

      await repository.publish(fullReading);

      final request = adapter.last;
      expect(
        body(request).keys.toSet().difference(
          DeviceDiagnosticsRequestModel.contractKeys,
        ),
        isEmpty,
      );
      final wire = '${request.path} ${request.queryParameters} '
          '${jsonEncode(request.data)}';
      for (final secret in [
        testDeviceId,
        testPublicId,
        testDeviceSecret,
        testDeviceJwt,
        'reportedAt',
        'deviceId',
      ]) {
        expect(wire, isNot(contains(secret)), reason: secret);
      }
    });

    test('16. without a Device JWT nothing is sent and no login is started',
        () async {
      build([_Reply(200, receipt())], withToken: false);

      expect(await repository.publish(fullReading), const DiagnosticsNotSent());
      expect(adapter.requests, isEmpty);
      expect(authRepository.loginCount, 0);
    });
  });

  group('18-24. the answers', () {
    test('18. 200 applied: false is processed and superseded, not an error',
        () async {
      build([_Reply(200, receipt(applied: false))]);

      expect(
        await repository.publish(fullReading),
        DiagnosticsPublished(sent: fullReading, applied: false),
      );
    });

    test('a 200 that is not the backend\'s answer proves nothing', () async {
      build([const _Reply(200, {'ok': true})]);

      final outcome = await repository.publish(fullReading);
      expect(outcome, isA<DiagnosticsFailed>());
      expect((outcome as DiagnosticsFailed).failure, isA<ServerFailure>());
    });

    test('19. 400 is a validation failure', () async {
      build([const _Reply(400, {'statusCode': 400})]);

      expect(
        await repository.publish(fullReading),
        const DiagnosticsFailed(ValidationFailure()),
      );
    });

    test('20. 401 renews the Device JWT once and repeats with the new one',
        () async {
      build([const _Reply(401, {'statusCode': 401}), _Reply(200, receipt())]);

      final outcome = await repository.publish(fullReading);

      expect(authRepository.loginCount, 1);
      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests.first.headers['Authorization'],
        'Bearer $testDeviceJwt',
      );
      expect(
        adapter.requests.last.headers['Authorization'],
        'Bearer ${testRenewedSession.token}',
      );
      expect(body(adapter.requests.last), body(adapter.requests.first));
      expect(outcome, DiagnosticsPublished(sent: fullReading, applied: true));
      expect(revocations, isEmpty);
    });

    test('401 again with the renewed token: one renewal, no loop', () async {
      build([const _Reply(401, {'statusCode': 401})]);

      final outcome = await repository.publish(fullReading);

      expect(authRepository.loginCount, 1);
      expect(adapter.requests, hasLength(2));
      expect(outcome, const DiagnosticsFailed(AuthFailure()));
      expect(revocations, isEmpty);
    });

    test('I. 401 and the renewal refused with DEVICE_CREDENTIAL_REJECTED: '
        'reported once, nothing repeated', () async {
      build([const _Reply(401, {'statusCode': 401})]);
      authRepository.loginResult = loginRejected;

      final outcome = await repository.publish(fullReading);
      await Future<void>.delayed(Duration.zero);

      expect(adapter.requests, hasLength(1));
      expect(outcome, const DiagnosticsFailed(CredentialRejectedFailure()));
      expect(revocations, hasLength(1));
      expect(storage.clearCount, 0, reason: 'the credential is never wiped');
    });

    test('401 and the renewal unreachable: transient, credential kept',
        () async {
      build([const _Reply(401, {'statusCode': 401})]);
      authRepository.loginResult = loginUnreachable;

      final outcome = await repository.publish(fullReading);

      expect(adapter.requests, hasLength(1));
      expect(outcome, const DiagnosticsFailed(NetworkFailure()));
      expect(revocations, isEmpty);
    });

    test('21. 429 with the code: the wait the backend asks for', () async {
      build([const _Reply(429, rateLimitedBody)]);

      expect(
        await repository.publish(fullReading),
        const DiagnosticsRateLimited(Duration(seconds: 6)),
      );
    });

    test('429 with the code and no usable wait: a conservative minute',
        () async {
      build([
        const _Reply(429, {
          'statusCode': 429,
          'code': 'DEVICE_DIAGNOSTICS_RATE_LIMITED',
          'retryAfterSeconds': '6',
        }),
      ]);

      expect(
        await repository.publish(fullReading),
        const DiagnosticsRateLimited(Duration(seconds: 60)),
      );
    });

    test('429 without the code is not the backend\'s limit: a server failure',
        () async {
      build([const _Reply(429, {'statusCode': 429})]);

      final outcome = await repository.publish(fullReading);

      expect(outcome, isA<DiagnosticsFailed>());
      final failure = (outcome as DiagnosticsFailed).failure;
      expect(failure, isA<ServerFailure>());
      expect((failure as ServerFailure).statusCode, 429);
    });

    test('22-23. 500 and 503 are server failures with their status', () async {
      for (final status in [500, 503]) {
        build([_Reply(status, {'statusCode': status})]);
        final outcome = await repository.publish(fullReading);
        final failure = (outcome as DiagnosticsFailed).failure;
        expect(failure, isA<ServerFailure>());
        expect((failure as ServerFailure).statusCode, status);
      }
    });

    test('404 (a backend without the endpoint) is not found', () async {
      build([const _Reply(404, {'statusCode': 404})]);

      expect(
        await repository.publish(fullReading),
        const DiagnosticsFailed(NotFoundFailure()),
      );
    });

    test('24-25. a timeout and a lost connection are network failures',
        () async {
      for (final type in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.connectionError,
      ]) {
        build([_Reply.error(type)]);
        expect(
          await repository.publish(fullReading),
          const DiagnosticsFailed(NetworkFailure()),
          reason: type.name,
        );
      }
    });
  });

  group('32-34. the authorisation it started under', () {
    test('withdrawn while the renewal ran: the repeat is never sent', () async {
      build([const _Reply(401, {'statusCode': 401}), _Reply(200, receipt())]);
      authRepository.loginGate = Completer<void>();

      final outcome = repository.publish(fullReading);
      await until(() => authRepository.loginCount == 1);
      expect(adapter.requests, hasLength(1));

      // The session withdraws authorisation (a refusal, a stop, a new
      // enrollment) while the renewal is on the wire.
      tokenStore.clear();
      authRepository.loginGate!.complete();

      expect(await outcome, const DiagnosticsNotSent());
      expect(adapter.requests, hasLength(1));
    });

    test('withdrawn and re-granted (a new login): still not sent with the '
        'newer token', () async {
      build([const _Reply(401, {'statusCode': 401}), _Reply(200, receipt())]);
      authRepository.loginGate = Completer<void>();

      final outcome = repository.publish(fullReading);
      await until(() => authRepository.loginCount == 1);

      tokenStore
        ..clear()
        ..save('a.newer.session');
      authRepository.loginGate!.complete();

      expect(await outcome, const DiagnosticsNotSent());
      expect(adapter.requests, hasLength(1));
    });
  });
}
