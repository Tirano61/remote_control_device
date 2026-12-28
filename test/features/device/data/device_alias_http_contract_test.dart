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
import 'package:remote_control_device/features/device/data/datasources/device_alias_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/models/device_activation_model.dart';
import 'package:remote_control_device/features/device/data/models/device_session_model.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/device_alias_repository_impl.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';

import '../../../fakes/device_fakes.dart';

typedef _Reply = ({int status, Object body, DioExceptionType? error});

_Reply _reply(int status, [Object body = const <String, Object>{}]) =>
    (status: status, body: body, error: null);
_Reply _fails(DioExceptionType error) => (status: 0, body: '', error: error);

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.replies);

  final List<_Reply> replies;
  final List<RequestOptions> requests = [];

  /// Run when a request reaches the wire, before its reply.
  void Function()? onRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    onRequest?.call();
    final reply = replies[(requests.length - 1).clamp(0, replies.length - 1)];
    if (reply.error case final type?) {
      throw DioException(requestOptions: options, type: type);
    }
    return ResponseBody.fromString(
      jsonEncode(reply.body),
      reply.status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _RecordingAdapter adapter;
  late InMemoryDeviceTokenStore tokenStore;
  late FakeDeviceAuthRepository auth;
  late List<void> revocations;
  late DeviceAliasRepositoryImpl repository;

  void build(List<_Reply> replies) {
    adapter = _RecordingAdapter(replies);
    tokenStore = InMemoryDeviceTokenStore()..save(testDeviceJwt);
    auth = FakeDeviceAuthRepository(
      loginResult: const Ok(testRenewedSession),
      tokenStore: tokenStore,
    );
    final revocation = DeviceCredentialRevocation();
    revocations = [];
    revocation.revocations.listen(revocations.add);
    final client = ApiClient(
      config: const AppConfig(backendBaseUrl: 'http://backend.test:3000'),
      tokenStore: tokenStore,
    )..dio.httpClientAdapter = adapter;
    repository = DeviceAliasRepositoryImpl(
      aliasDataSource: DeviceAliasRemoteDataSourceImpl(client),
      authDataSource: DeviceAuthRemoteDataSourceImpl(client),
      authenticatedRequest: AuthenticatedDeviceRequest(
        renewDeviceToken: RenewDeviceToken(
          loadDeviceCredentials: LoadDeviceCredentials(
            FakeDeviceCredentialsStorage(testCredentials),
          ),
          authenticateDevice: AuthenticateDevice(auth),
        ),
        revocation: revocation,
      ),
      tokenStore: tokenStore,
    );
  }

  test('PUT /device/alias with the Device JWT and the alias alone', () async {
    build([_reply(200, {'alias': 'Norte'})]);
    expect(await repository.save('Norte'), const DeviceAliasStored('Norte'));
    final request = adapter.requests.single;
    expect(request.method, 'PUT');
    expect(request.path, '/device/alias');
    expect(request.headers['Authorization'], 'Bearer $testDeviceJwt');
    expect(request.data, {'alias': 'Norte'});
  });

  test('removing sends an explicit null', () async {
    build([_reply(200, {'alias': null})]);
    expect(await repository.save(null), const DeviceAliasStored(null));
    expect(jsonEncode(adapter.requests.single.data), '{"alias":null}');
  });

  test('an expired JWT is renewed and the save repeated once', () async {
    build([_reply(401), _reply(200, {'alias': 'Norte'})]);
    expect(await repository.save('Norte'), const DeviceAliasStored('Norte'));
    expect(auth.loginCount, 1);
    expect(
      adapter.requests.last.headers['Authorization'],
      'Bearer $testRenewedDeviceJwt',
    );
  });

  test('a second 401 ends there and withdraws nothing', () async {
    build([_reply(401)]);
    expect(
      await repository.save('Norte'),
      const DeviceAliasRefused(AuthFailure()),
    );
    expect(adapter.requests, hasLength(2));
    await pumpEventQueue();
    expect(revocations, isEmpty);
  });

  test('a rejected credential is reported', () async {
    build([_reply(401)]);
    auth.loginResult = loginRejected;
    expect(
      await repository.save('Norte'),
      const DeviceAliasRefused(CredentialRejectedFailure()),
    );
    await pumpEventQueue();
    expect(revocations, hasLength(1));
  });

  test('a 401 whose renewal is unreachable was not saved', () async {
    build([_reply(401)]);
    auth.loginResult = loginUnreachable;
    expect(
      await repository.save('Norte'),
      const DeviceAliasRefused(NetworkFailure()),
    );
  });

  test('429: the wait of the contract, or a fallback', () async {
    build([
      _reply(429, {'code': 'DEVICE_ALIAS_RATE_LIMITED', 'retryAfterSeconds': 4}),
      _reply(429, {'code': 'DEVICE_ALIAS_RATE_LIMITED'}),
      _reply(429),
    ]);
    expect(
      await repository.save('a'),
      const DeviceAliasRateLimited(Duration(seconds: 4)),
    );
    expect(
      await repository.save('a'),
      const DeviceAliasRateLimited(deviceAliasRateLimitFallback),
    );
    // Without the code it is a proxy's: refused, with no wait to obey.
    expect(await repository.save('a'), isA<DeviceAliasRefused>());
  });

  test('a 4xx says nothing was saved', () async {
    build([_reply(400), _reply(403), _reply(404)]);
    expect(
      await repository.save('a'),
      const DeviceAliasRefused(ValidationFailure()),
    );
    expect(await repository.save('a'), isA<DeviceAliasRefused>());
    expect(await repository.save('a'), isA<DeviceAliasRefused>());
  });

  test('anything else leaves it in doubt', () async {
    build([
      _fails(DioExceptionType.receiveTimeout),
      _fails(DioExceptionType.connectionError),
      _reply(500),
      _reply(504),
      _reply(302),
      _reply(200, {'ok': true}),
      _reply(200, {'alias': 7}),
      _reply(200, '<html>'),
    ]);
    for (var i = 0; i < adapter.replies.length; i++) {
      expect(
        await repository.save('a'),
        const DeviceAliasUnanswered(),
        reason: 'reply $i',
      );
    }
  });

  test('is not sent again once the authorisation is withdrawn', () async {
    build([_reply(401), _reply(200, {'alias': 'Norte'})]);
    adapter.onRequest = tokenStore.clear;
    expect(
      await repository.save('Norte'),
      const DeviceAliasRefused(AuthFailure()),
    );
    expect(adapter.requests, hasLength(1));
  });

  group('reading it', () {
    const body = {
      'id': testDeviceId,
      'publicId': testPublicId,
      'name': testPublicId,
      'alias': 'Norte',
      'isActive': true,
    };

    test('check-status, renewing an expired JWT', () async {
      build([_reply(401), _reply(200, body)]);
      final device = (await repository.readIdentity()).valueOrNull!;
      expect(adapter.requests.last.path, '/device-auth/check-status');
      expect(device.alias, 'Norte');
      expect(device.administrativeName, isNull);
    });

    test('login and activation carry it; null, absent or odd is none', () {
      for (final (value, expected) in [
        ('Norte', 'Norte'),
        (null, null),
        (7, null),
        ('', null),
      ]) {
        final json = {...body, 'alias': value};
        expect(
          DeviceSessionModel.fromJson({
            ...json,
            'token': testDeviceJwt,
          }).toEntity().device.alias,
          expected,
        );
        expect(
          DeviceActivationModel.fromJson({
            ...json,
            'activated': true,
            'deviceId': testDeviceId,
            'deviceSecret': testDeviceSecret,
          }).toEntity().alias,
          expected,
        );
      }
      expect(
        DeviceSessionModel.fromJson({
          ...body,
          'token': testDeviceJwt,
        }..remove('alias')).toEntity().device.alias,
        isNull,
      );
    });
  });
}
