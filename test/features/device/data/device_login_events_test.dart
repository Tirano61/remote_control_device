import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/models/device_identity_model.dart';
import 'package:remote_control_device/features/device/data/models/device_login_request_model.dart';
import 'package:remote_control_device/features/device/data/models/device_session_model.dart';
import 'package:remote_control_device/features/device/data/repositories/device_auth_repository_impl.dart';

import '../../../fakes/device_fakes.dart';

class _ScriptedAuthDataSource implements DeviceAuthRemoteDataSource {
  Completer<void>? gate;
  ApiException? failure;

  @override
  Future<DeviceSessionModel> login(DeviceLoginRequestModel request) async {
    await gate?.future;
    if (failure case final failure?) throw failure;
    return DeviceSessionModel(
      device: DeviceIdentityModel.fromJson(const {
        'id': testDeviceId,
        'publicId': testPublicId,
        'name': testDeviceName,
        'isActive': true,
      }),
      token: testDeviceJwt,
    );
  }

  @override
  Future<DeviceIdentityModel> checkStatus() => throw UnimplementedError();
}

/// Prompt 48: a login is reported to whoever publishes after one (diagnostics)
/// exactly when its Device JWT became the session token.
void main() {
  late _ScriptedAuthDataSource dataSource;
  late InMemoryDeviceTokenStore tokenStore;
  late DeviceLoginEvents events;
  late List<void> reported;
  late DeviceAuthRepositoryImpl repository;

  setUp(() {
    dataSource = _ScriptedAuthDataSource();
    tokenStore = InMemoryDeviceTokenStore();
    events = DeviceLoginEvents();
    reported = [];
    events.logins.listen(reported.add);
    repository = DeviceAuthRepositoryImpl(
      remoteDataSource: dataSource,
      tokenStore: tokenStore,
      loginEvents: events,
    );
  });

  tearDown(() => events.dispose());

  test('a login whose token is installed is reported once', () async {
    expect(await repository.login(testCredentials), isA<Ok<Object?>>());
    await pumpEventQueue();

    expect(tokenStore.token, testDeviceJwt);
    expect(reported, hasLength(1));
  });

  test('a login overtaken by a withdrawal installs nothing and reports '
      'nothing', () async {
    dataSource.gate = Completer<void>();
    final login = repository.login(testCredentials);
    tokenStore.clear();
    dataSource.gate!.complete();
    await login;
    await pumpEventQueue();

    expect(tokenStore.hasToken, isFalse);
    expect(reported, isEmpty);
  });

  test('a refused or failed login is not reported', () async {
    dataSource.failure = const DeviceCredentialRejectedApiException();
    expect(
      (await repository.login(testCredentials)).failureOrNull,
      isA<CredentialRejectedFailure>(),
    );
    dataSource.failure = const NetworkApiException();
    await repository.login(testCredentials);
    await pumpEventQueue();

    expect(reported, isEmpty);
  });

  test('the event carries nothing', () async {
    final values = <Object?>[];
    events.logins.listen(values.add);
    await repository.login(testCredentials);
    await pumpEventQueue();

    expect(values, [null]);
  });
}
