// The alias end to end with real HTTP, against a real remote_control_backend
// on a disposable PostgreSQL.
//
// Real ApiClient, data sources, repositories, AuthenticatedDeviceRequest, use
// cases and DeviceAliasBloc. Not the tablet's: the network faults, made by an
// adapter around the real one.
//
// It creates and enrolls a device of its own through the admin API, and
// deactivates it at the end. Run it only against a disposable backend.
//
// Skipped unless ALIAS_HARNESS is set:
//
//   ALIAS_HARNESS=1
//   ALIAS_BACKEND (http://127.0.0.1:3200)
//   ALIAS_ADMIN_EMAIL, ALIAS_ADMIN_PASSWORD   the isolated admin
//   ALIAS_JWT_TTL_S   the backend's DEVICE_JWT_EXPIRES_IN, in seconds (5)
@Timeout(Duration(minutes: 2))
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
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/datasources/device_alias_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/models/device_activation_model.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/device_alias_repository_impl.dart';
import 'package:remote_control_device/features/device/data/repositories/device_auth_repository_impl.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/read_device_identity.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/domain/usecases/save_device_alias.dart';
import 'package:remote_control_device/features/device/presentation/bloc/alias/device_alias_bloc.dart';

import '../fakes/device_fakes.dart';

final Map<String, String> _env = Platform.environment;
final bool _enabled = _env['ALIAS_HARNESS'] != null;
final String _backend = _env['ALIAS_BACKEND'] ?? 'http://127.0.0.1:3200';
final int _jwtTtlSeconds = int.parse(_env['ALIAS_JWT_TTL_S'] ?? '5');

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

/// The real adapter, with a network that can fail around it.
class _FaultyNetwork implements HttpClientAdapter {
  final IOHttpClientAdapter _real = IOHttpClientAdapter();
  final List<String> log = [];

  /// Nothing reaches the backend.
  bool offline = false;

  /// The next save reaches the backend and its answer is lost.
  bool loseNextAnswer = false;

  /// The next save is given up by the client and reaches the backend when
  /// this completes.
  Completer<void>? delayNextSave;
  Future<void>? delayed;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final name = '${options.method} ${options.path}';
    final isSave = options.path == DeviceAliasRemoteDataSourceImpl.path;
    DioException lost() => DioException.connectionError(
      requestOptions: options,
      reason: 'simulated',
    );
    if (offline) {
      log.add('$name offline');
      throw lost();
    }
    if (delayNextSave case final gate? when isSave) {
      delayNextSave = null;
      final body = requestStream == null
          ? <Uint8List>[]
          : await requestStream.toList();
      delayed = gate.future.then((_) async {
        final answer = await _real.fetch(
          options,
          Stream.fromIterable(body),
          null,
        );
        await answer.stream.drain<void>();
        log.add('$name late ${answer.statusCode}');
      });
      throw lost();
    }
    final answer = await _real.fetch(options, requestStream, cancelFuture);
    if (loseNextAnswer && isSave) {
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
  late String publicId;
  late String deviceId;
  late FakeDeviceCredentialsStorage storage;
  late _FaultyNetwork network;
  late DeviceAliasRepositoryImpl repository;
  late DeviceAuthRepositoryImpl authRepository;
  late DeviceAliasBloc bloc;

  Future<dynamic> asAdmin(String method, [Object? body]) =>
      _call(method, '/devices/$deviceId', bearer: adminToken, body: body);

  /// What a technician sees.
  Future<String?> stored() async => (await asAdmin('GET'))['alias'] as String?;

  Future<void> send(
    DeviceAliasEvent event,
    bool Function(DeviceAliasState) until,
  ) async {
    bloc.add(event);
    await pumpEventQueue();
    if (!until(bloc.state)) {
      await bloc.stream.firstWhere(until).timeout(const Duration(seconds: 10));
    }
  }

  Future<void> open() => send(
    const DeviceAliasEditRequested(),
    (state) => state.editor?.refreshing == false,
  );

  Future<void> save(String text) async {
    if (bloc.state.editor == null) await open();
    bloc.add(DeviceAliasDraftChanged(text));
    await send(
      const DeviceAliasSaveRequested(),
      (state) => state.editor?.saving != true,
    );
  }

  /// A process of its own for the backend's rate limit: a new device.
  Future<void> enroll({String? name}) async {
    final created = await _call(
      'POST',
      '/devices',
      bearer: adminToken,
      body: {'name': ?name},
    );
    deviceId = created['id'] as String;
    publicId = created['publicId'] as String;
    final enrollment = await _call(
      'POST',
      '/devices/$deviceId/enrollment',
      bearer: adminToken,
    );
    final activation = DeviceActivationModel.fromJson(
      await _call(
            'POST',
            '/device-enrollment/activate',
            body: {'publicId': publicId, 'code': enrollment['enrollmentCode']},
          )
          as Map<String, dynamic>,
    ).toEntity();
    expect(activation.name, name ?? publicId);
    expect(activation.alias, isNull);
    storage = FakeDeviceCredentialsStorage(activation.credentials);

    network = _FaultyNetwork();
    final tokenStore = InMemoryDeviceTokenStore();
    final client = ApiClient(
      config: AppConfig(backendBaseUrl: _backend),
      tokenStore: tokenStore,
    )..dio.httpClientAdapter = network;
    authRepository = DeviceAuthRepositoryImpl(
      remoteDataSource: DeviceAuthRemoteDataSourceImpl(client),
      tokenStore: tokenStore,
    );
    repository = DeviceAliasRepositoryImpl(
      aliasDataSource: DeviceAliasRemoteDataSourceImpl(client),
      authDataSource: DeviceAuthRemoteDataSourceImpl(client),
      authenticatedRequest: AuthenticatedDeviceRequest(
        renewDeviceToken: RenewDeviceToken(
          loadDeviceCredentials: LoadDeviceCredentials(storage),
          authenticateDevice: AuthenticateDevice(authRepository),
        ),
        revocation: DeviceCredentialRevocation(),
      ),
      tokenStore: tokenStore,
    );
    final session = await authRepository.login(storage.credentials!);
    bloc = DeviceAliasBloc(
      device: session.valueOrNull!.device,
      readDeviceIdentity: ReadDeviceIdentity(repository),
      saveDeviceAlias: SaveDeviceAlias(repository),
    );
  }

  setUpAll(() async {
    if (!_enabled) return;
    adminToken = (await _call(
      'POST',
      '/auth/login',
      body: {
        'email': _env['ALIAS_ADMIN_EMAIL'],
        'password': _env['ALIAS_ADMIN_PASSWORD'],
      },
    ))['token'] as String;
  });

  tearDown(() async {
    if (!_enabled) return;
    await bloc.close();
    await asAdmin('PATCH', {'isActive': false});
  });

  test('new, changed, removed, and what an admin changed', () async {
    await enroll(name: 'Alias host isolated');
    await save('  Balanza Planta Norte ');
    expect(await stored(), 'Balanza Planta Norte');
    expect(bloc.state.device.alias, 'Balanza Planta Norte');

    await save('Báscula Nº 2 😀');
    expect(await stored(), 'Báscula Nº 2 😀');

    await asAdmin('PATCH', {'alias': 'Del admin', 'name': 'Otro nombre'});
    await open();
    expect(bloc.state.editor!.draft, 'Del admin');
    expect(bloc.state.device.administrativeName, 'Otro nombre');

    await send(
      const DeviceAliasRemoveRequested(),
      (state) => state.editor == null,
    );
    expect(await stored(), isNull);

    // The alias comes in the login too.
    await asAdmin('PATCH', {'alias': 'Otra vez'});
    final login = await authRepository.login(storage.credentials!);
    expect(login.valueOrNull!.device.alias, 'Otra vez');
  }, skip: !_enabled);

  test('a device without an administrative name', () async {
    await enroll();
    expect(bloc.state.device.name, publicId);
    expect(bloc.state.device.administrativeName, isNull);
  }, skip: !_enabled);

  test('the backend agrees with the rules checked here', () async {
    await enroll(name: 'Alias host rules');
    expect(
      await repository.save('😀' * 60),
      DeviceAliasStored('😀' * 60),
    );
    expect(await repository.save('a' * 61), isA<DeviceAliasRefused>());
    expect(await repository.save('a\u200Bb'), isA<DeviceAliasRefused>());
    expect(await stored(), '😀' * 60);
  }, skip: !_enabled);

  test('an expired Device JWT is renewed without the user noticing', () async {
    await enroll(name: 'Alias host expiry');
    await open();
    await Future<void>.delayed(Duration(seconds: _jwtTtlSeconds + 1));
    network.log.clear();
    await save('Con token nuevo');
    expect(network.log, [
      'PUT /device/alias 401',
      'POST /device-auth/login 200',
      'PUT /device/alias 200',
    ]);
    expect(await stored(), 'Con token nuevo');
  }, skip: !_enabled);

  test('an answer that is lost: it asks, and finds it saved', () async {
    await enroll(name: 'Alias host lost');
    network.loseNextAnswer = true;
    await save('Perdida');
    expect(bloc.state.message, const DeviceAliasSavedMessage(removed: false));
    expect(bloc.state.device.alias, 'Perdida');
    expect(network.log.where((it) => it.startsWith('PUT')), hasLength(1));
  }, skip: !_enabled);

  test('offline it cannot be confirmed; back online it says it is not there, '
      'and saving again works', () async {
    await enroll(name: 'Alias host offline');
    await open();
    network.offline = true;
    await save('Sin red');
    expect(bloc.state.message, const DeviceAliasUnconfirmedMessage());
    expect(bloc.state.editor!.draft, 'Sin red');

    network.offline = false;
    await send(
      const DeviceAliasConnectionRestored(),
      (state) => state.message is DeviceAliasNotSeenMessage,
    );
    expect(await stored(), isNull);
    await save('Sin red');
    expect(await stored(), 'Sin red');
  }, skip: !_enabled);

  test('a save that arrives late is seen the next time it opens', () async {
    await enroll(name: 'Alias host late');
    await save('Primero');
    final arrival = Completer<void>();
    network.delayNextSave = arrival;
    await save('Tardío');
    expect(bloc.state.message, const DeviceAliasNotSeenMessage('Primero'));

    arrival.complete();
    await network.delayed;
    expect(await stored(), 'Tardío');
    bloc.add(const DeviceAliasEditCancelled());
    await pumpEventQueue();
    await open();
    expect(bloc.state.device.alias, 'Tardío');
    expect(bloc.state.message, isNull);
  }, skip: !_enabled);

  test('the rate limit: 10 in a burst, then the wait it says', () async {
    await enroll(name: 'Alias host limit');
    for (var i = 0; i < 10; i++) {
      expect(await repository.save('n$i'), isA<DeviceAliasStored>());
    }
    await save('Once');
    final wait = bloc.state.saveWait!;
    expect(wait.inSeconds, inInclusiveRange(1, 6));
    expect(bloc.state.editor!.draft, 'Once');
    expect(await stored(), 'n9');

    await bloc.stream.firstWhere((state) => state.saveWait == null);
    await save('Once');
    expect(await stored(), 'Once');
  }, skip: !_enabled);
}
