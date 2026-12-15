import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/webrtc/data/datasources/ice_configuration_remote_data_source.dart';
import 'package:remote_control_device/features/webrtc/data/models/ice_configuration_model.dart';
import 'package:remote_control_device/features/webrtc/data/repositories/ice_configuration_repository_impl.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';

import '../../../fakes/device_fakes.dart';
import '../../../fakes/ice_fakes.dart';
import '../../../fakes/remote_session_fakes.dart';

/// `GET /device/remote-sessions/:id/ice-config` against
/// `docs/backend/ENDPOINTS.md`: what leaves, what each answer means, and what
/// of a response is accepted. The numbers are those of the cases Prompt 49
/// lists.

/// One scripted HTTP reply: a status and a body, or a transport error.
class _Reply {
  const _Reply(this.statusCode, [this.body = const <String, Object?>{}])
    : error = null,
      raw = null;
  const _Reply.raw(this.statusCode, this.raw)
    : error = null,
      body = const <String, Object?>{};
  const _Reply.error(DioExceptionType this.error)
    : statusCode = 0,
      raw = null,
      body = const <String, Object?>{};

  final int statusCode;
  final Object body;
  final String? raw;
  final DioExceptionType? error;
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.replies);

  final List<_Reply> replies;
  final List<RequestOptions> requests = [];

  /// When set, every request waits for it — to act while one is on the wire.
  Completer<void>? gate;

  /// Requests whose cancellation reached the transport.
  int cancelled = 0;
  int _served = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    unawaited(cancelFuture?.then((_) => cancelled++));
    await gate?.future;
    final reply = replies[_served.clamp(0, replies.length - 1)];
    _served++;
    if (reply.error case final type?) {
      throw DioException(requestOptions: options, type: type);
    }
    return ResponseBody.fromString(
      reply.raw ?? jsonEncode(reply.body),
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
  late _RecordingAdapter adapter;
  late InMemoryDeviceTokenStore tokenStore;
  late FakeDeviceAuthRepository authRepository;
  late List<void> revocations;
  late IceConfigurationRepositoryImpl repository;
  late Completer<void> abandoned;

  void build(List<_Reply> replies, {bool withToken = true}) {
    adapter = _RecordingAdapter(replies);
    abandoned = Completer<void>();
    tokenStore = InMemoryDeviceTokenStore();
    if (withToken) tokenStore.save(testDeviceJwt);
    authRepository = FakeDeviceAuthRepository(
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
    repository = IceConfigurationRepositoryImpl(
      remoteDataSource: IceConfigurationRemoteDataSourceImpl(client),
      authenticatedRequest: AuthenticatedDeviceRequest(
        renewDeviceToken: RenewDeviceToken(
          loadDeviceCredentials: LoadDeviceCredentials(
            FakeDeviceCredentialsStorage(testCredentials),
          ),
          authenticateDevice: AuthenticateDevice(authRepository),
        ),
        revocation: revocation,
      ),
      tokenStore: tokenStore,
    );
  }

  Future<IceConfigurationAnswer> request() =>
      repository.request(testRemoteSessionId, abandoned: abandoned.future);

  Future<WebRtcIceConfiguration> issuedFor(Map<String, Object?> body) async {
    build([_Reply(200, body)]);
    final answer = await request();
    return (answer as IceConfigurationIssued).issued.configuration;
  }

  group('the request', () {
    test(
      'names the session in the path and authenticates as the device',
      () async {
        build([_Reply(200, iceResponse())]);

        await request();

        final sent = adapter.requests.single;
        expect(sent.method, 'GET');
        expect(
          sent.uri.toString(),
          'http://backend.test:3000/device/remote-sessions/'
          '$testRemoteSessionId/ice-config',
        );
        expect(sent.headers['Authorization'], 'Bearer $testDeviceJwt');
      },
    );

    test('carries no credential and no identifier anywhere else', () async {
      build([_Reply(200, iceResponse())]);

      await request();

      final sent = adapter.requests.single;
      expect(sent.queryParameters, isEmpty);
      expect(sent.data, isNull);
      expect(sent.uri.toString(), isNot(contains(testDeviceSecret)));
      expect(sent.uri.toString(), isNot(contains(testDeviceId)));
    });

    test('never leaves without a Device JWT', () async {
      build([_Reply(200, iceResponse())], withToken: false);

      expect(await request(), const IceConfigurationWithdrawn());
      expect(adapter.requests, isEmpty);
      expect(authRepository.loginCount, 0);
    });

    test('is cancelled on the transport when nobody waits for it', () async {
      build([_Reply(200, iceResponse())]);
      adapter.gate = Completer<void>();

      final answer = request();
      await pumpEventQueue();
      abandoned.complete();

      expect(await answer, const IceConfigurationUnavailable());
      expect(adapter.cancelled, 1);
    });
  });

  group('a 200', () {
    test('1. with nothing configured is an empty configuration', () async {
      build([_Reply(200, iceResponse())]);

      final issued = (await request() as IceConfigurationIssued).issued;

      expect(issued.remoteSessionId, testRemoteSessionId);
      expect(issued.configuration, const WebRtcIceConfiguration.none());
      expect(issued.ttl, isNull);
      expect(issued.expiresAt, isNull);
    });

    test('2. with only STUN has no credentials', () async {
      final configuration = await issuedFor(iceResponse(stun: true));

      expect(configuration.iceServers.single.urls, [testStunUrl]);
      expect(configuration.iceServers.single.username, isNull);
      expect(configuration.iceServers.single.credential, isNull);
    });

    test('3. with only TURN', () async {
      final configuration = await issuedFor(iceResponse(turn: [testTurnUdp]));

      expect(configuration.iceServers.single.urls, [testTurnUdp]);
      expect(configuration.iceServers.single.username, testTurnUsername);
      expect(configuration.iceServers.single.credential, testTurnCredential);
    });

    test('4–9. with STUN and TURN over UDP, TCP and TLS', () async {
      final configuration = await issuedFor(
        iceResponse(stun: true, turn: [testTurnUdp, testTurnTcp, testTurnTls]),
      );

      expect(configuration.transportPolicy, WebRtcIceTransportPolicy.all);
      expect(configuration.iceServers, const [
        WebRtcIceServer([testStunUrl]),
        WebRtcIceServer(
          [testTurnUdp, testTurnTcp, testTurnTls],
          username: testTurnUsername,
          credential: testTurnCredential,
        ),
      ]);
    });

    test('10–11. carries the validity of the credentials', () async {
      build([
        _Reply(200, iceResponse(turn: [testTurnUdp], ttlSeconds: 300)),
      ]);

      final issued = (await request() as IceConfigurationIssued).issued;

      expect(issued.ttl, const Duration(seconds: 300));
      expect(issued.expiresAt, DateTime.utc(2026, 12, 15, 15));
    });

    test('may bring fields this build does not know', () async {
      final configuration = await issuedFor({
        ...iceResponse(stun: true),
        'region': 'sa-east',
      });

      expect(configuration.iceServers, hasLength(1));
    });
  });

  group('a URL', () {
    const valid = [
      'stun:stun.example.net',
      'stun:stun.example.net:3478',
      'stuns:stun.example.net:5349',
      'stun:192.0.2.10:3478',
      'stun:[2001:db8::1]:3478',
      'turn:turn.example.net',
      'turn:turn.example.net:3478?transport=udp',
      'turn:turn.example.net:3478?transport=tcp',
      'turns:turn.example.net:443?transport=tcp',
      'turn:[2001:db8::1]:3478?transport=udp',
    ];
    for (final url in valid) {
      test('$url is accepted', () async {
        final configuration = await issuedFor(
          url.startsWith('turn')
              ? iceResponse(turn: [url])
              : iceResponse(stun: true, stunUrl: url),
        );
        expect(configuration.iceServers.single.urls, [url]);
      });
    }

    const invalid = [
      '',
      ' ',
      'stun:',
      'turn.example.net:3478',
      'http://turn.example.net',
      'STUN:stun.example.net',
      'stun://stun.example.net',
      'stun:stun.example.net:0',
      'stun:stun.example.net:70000',
      'stun:stun.example.net:port',
      'stun:stun example.net',
      'stun:stun.example.net?transport=udp',
      'stun:999.1.1.1:3478',
      'stun:[not-an-ip]:3478',
      'turn:user:password@turn.example.net',
      'turn:turn.example.net:3478?transport=sctp',
      'turn:turn.example.net:3478/path',
      'turn:-turn.example.net',
    ];
    for (final url in invalid) {
      test('13. "$url" refuses the whole configuration', () async {
        build([
          _Reply(200, {
            ...iceResponse(turn: [testTurnUdp]),
            'iceServers': [
              {
                'urls': [testStunUrl],
              },
              {
                'urls': [testTurnUdp, url],
                'username': testTurnUsername,
                'credential': testTurnCredential,
              },
            ],
          }),
        ]);

        // Not even the valid servers beside it are used.
        expect(await request(), const IceConfigurationMalformed());
      });
    }
  });

  group('12, 14. a 200 that is not the documented one is refused whole', () {
    Map<String, Object?> withServers(List<Object?> servers) => {
      ...iceResponse(),
      'iceServers': servers,
    };
    Map<String, Object?> withTurn(Map<String, Object?> server) => {
      ...iceResponse(turn: [testTurnUdp]),
      'iceServers': [server],
    };

    final bodies = <String, Object>{
      'no iceServers': iceResponse()..remove('iceServers'),
      'iceServers is not a list': {...iceResponse(), 'iceServers': 'none'},
      'a server is not an object': withServers([testStunUrl]),
      'a server without urls': withServers([<String, Object?>{}]),
      'urls is a string': withServers([
        {'urls': testStunUrl},
      ]),
      'urls is empty': withServers([
        {'urls': <String>[]},
      ]),
      'a url is a number': withServers([
        {
          'urls': [3478],
        },
      ]),
      'TURN without a username': withTurn({
        'urls': [testTurnUdp],
        'credential': testTurnCredential,
      }),
      'TURN without a credential': withTurn({
        'urls': [testTurnUdp],
        'username': testTurnUsername,
      }),
      'an empty credential': withTurn({
        'urls': [testTurnUdp],
        'username': testTurnUsername,
        'credential': '',
      }),
      'a numeric username': withTurn({
        'urls': [testTurnUdp],
        'username': 1797345600,
        'credential': testTurnCredential,
      }),
      'a boolean credential': withTurn({
        'urls': [testTurnUdp],
        'username': testTurnUsername,
        'credential': true,
      }),
      'credentials on a STUN server': withServers([
        {
          'urls': [testStunUrl],
          'username': testTurnUsername,
          'credential': testTurnCredential,
        },
      ]),
      'no policy': iceResponse()..remove('iceTransportPolicy'),
      'an unknown policy': {...iceResponse(), 'iceTransportPolicy': 'none'},
      'relay only, with nothing to relay through': {
        ...iceResponse(stun: true),
        'iceTransportPolicy': 'relay',
      },
      'TURN with no validity': {
        ...iceResponse(turn: [testTurnUdp]),
        'ttlSeconds': null,
      },
      'TURN with no expiry': {
        ...iceResponse(turn: [testTurnUdp]),
        'expiresAt': null,
      },
      'a validity with nothing to expire': {...iceResponse(), 'ttlSeconds': 60},
      'a zero ttl': iceResponse(turn: [testTurnUdp], ttlSeconds: 0),
      'a negative ttl': iceResponse(turn: [testTurnUdp], ttlSeconds: -5),
      'an endless ttl': iceResponse(
        turn: [testTurnUdp],
        ttlSeconds: 9007199254740991,
      ),
      'a fractional ttl': {
        ...iceResponse(turn: [testTurnUdp]),
        'ttlSeconds': 3600.5,
      },
      'a ttl in a string': {
        ...iceResponse(turn: [testTurnUdp]),
        'ttlSeconds': '3600',
      },
      'an expiry that is not a date': {
        ...iceResponse(turn: [testTurnUdp]),
        'expiresAt': 'tomorrow',
      },
      'an expiry in a number': {
        ...iceResponse(turn: [testTurnUdp]),
        'expiresAt': 1797345600,
      },
      'a list': <Object>[],
    };

    for (final MapEntry(key: name, value: body) in bodies.entries) {
      test(name, () async {
        build([_Reply(200, body)]);
        expect(await request(), const IceConfigurationMalformed());
      });
    }

    test('not JSON at all', () async {
      build([const _Reply.raw(200, '<html>Sign in</html>')]);
      expect(await request(), const IceConfigurationMalformed());
    });

    test('cut short', () async {
      build([const _Reply.raw(200, '{"iceServers":[{"urls":["turn:tu')]);
      expect(await request(), const IceConfigurationMalformed());
    });
  });

  group('every other answer', () {
    test('21–22. a 401 renews the Device JWT once and asks again', () async {
      build([const _Reply(401), _Reply(200, iceResponse(stun: true))]);

      expect(await request(), isA<IceConfigurationIssued>());

      expect(authRepository.loginCount, 1);
      expect(
        [for (final sent in adapter.requests) sent.headers['Authorization']],
        ['Bearer $testDeviceJwt', 'Bearer $testRenewedDeviceJwt'],
      );
    });

    test('a 401 that survives the renewal is a refusal, not a loop', () async {
      build([const _Reply(401)]);

      expect(
        await request(),
        const IceConfigurationRefused(IceConfigurationRefusal.unauthorized),
      );
      expect(adapter.requests, hasLength(2));
      expect(authRepository.loginCount, 1);
      expect(revocations, isEmpty);
    });

    test('a rejected credential is reported once, nothing repeated', () async {
      build([const _Reply(401)]);
      authRepository.loginResult = loginRejected;

      expect(
        await request(),
        const IceConfigurationRefused(
          IceConfigurationRefusal.credentialRejected,
        ),
      );
      await pumpEventQueue();
      expect(revocations, hasLength(1));
      expect(adapter.requests, hasLength(1));
    });

    test('a renewal the backend could not answer teaches nothing', () async {
      build([const _Reply(401)]);
      authRepository.loginResult = loginUnreachable;

      expect(await request(), const IceConfigurationUnavailable());
      expect(revocations, isEmpty);
    });

    const refusals = {
      400: IceConfigurationRefusal.rejected,
      403: IceConfigurationRefusal.forbidden,
      404: IceConfigurationRefusal.notFound,
      409: IceConfigurationRefusal.sessionClosed,
      410: IceConfigurationRefusal.rejected,
    };
    for (final MapEntry(key: status, value: refusal) in refusals.entries) {
      test('23–25. $status is a refusal (${refusal.name})', () async {
        build([_Reply(status)]);

        expect(await request(), IceConfigurationRefused(refusal));
        expect(adapter.requests, hasLength(1));
        expect(authRepository.loginCount, 0);
      });
    }

    for (final status in [408, 500, 502, 503, 504]) {
      test('27–28. $status may go through later', () async {
        build([_Reply(status)]);

        expect(await request(), const IceConfigurationUnavailable());
        expect(adapter.requests, hasLength(1));
      });
    }

    test('26. a 429 carries the wait the backend asks for', () async {
      build([const _Reply(429, iceRateLimitedBody)]);

      expect(
        await request(),
        const IceConfigurationUnavailable(retryAfter: Duration(seconds: 2)),
      );
    });

    test('a 429 with the code and no usable wait falls back to 3 s', () async {
      build([
        _Reply(429, {...iceRateLimitedBody, 'retryAfterSeconds': 'soon'}),
      ]);

      expect(
        await request(),
        const IceConfigurationUnavailable(retryAfter: Duration(seconds: 3)),
      );
    });

    test(
      'a 429 from something in front of the backend names no wait',
      () async {
        build([
          const _Reply(429, {'retryAfterSeconds': 900}),
        ]);

        expect(await request(), const IceConfigurationUnavailable());
      },
    );

    test('a redirect is not followed and teaches nothing', () async {
      build([const _Reply(302)]);

      expect(await request(), const IceConfigurationUnavailable());
      expect(adapter.requests, hasLength(1));
    });

    for (final type in [
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.connectionError,
    ]) {
      test('29–30. ${type.name} may go through later', () async {
        build([_Reply.error(type)]);
        expect(await request(), const IceConfigurationUnavailable());
      });
    }
  });

  group('an authorisation withdrawn while it was being asked', () {
    test('36–37. discards the credentials that arrive', () async {
      build([
        _Reply(200, iceResponse(turn: [testTurnUdp])),
      ]);
      adapter.gate = Completer<void>();

      final answer = request();
      await pumpEventQueue();
      tokenStore.clear();
      adapter.gate!.complete();

      expect(await answer, const IceConfigurationWithdrawn());
    });

    test('38. also when a new enrollment has already signed in', () async {
      build([
        _Reply(200, iceResponse(turn: [testTurnUdp])),
      ]);
      adapter.gate = Completer<void>();

      final answer = request();
      await pumpEventQueue();
      tokenStore
        ..clear()
        ..save(testRenewedDeviceJwt);
      adapter.gate!.complete();

      expect(await answer, const IceConfigurationWithdrawn());
    });

    test('sends nothing after a renewal that lost it', () async {
      build([const _Reply(401), _Reply(200, iceResponse())]);
      authRepository.loginGate = Completer<void>();

      final answer = request();
      await pumpEventQueue();
      tokenStore.clear();
      authRepository.loginGate!.complete();

      expect(await answer, const IceConfigurationWithdrawn());
      expect(adapter.requests, hasLength(1));
    });

    test('nor after a renewal whose negotiation went away', () async {
      build([const _Reply(401), _Reply(200, iceResponse())]);
      authRepository.loginGate = Completer<void>();

      final answer = request();
      await pumpEventQueue();
      abandoned.complete();
      await pumpEventQueue();
      authRepository.loginGate!.complete();

      expect(await answer, const IceConfigurationUnavailable());
      expect(adapter.requests, hasLength(1));
    });
  });

  group('41. secrets', () {
    test('no error names the value it refused', () {
      const secret = 'turn:operator:hunter2@turn.example.net';
      final body =
          jsonDecode(jsonEncode(iceResponse(turn: [secret])))
              as Map<String, dynamic>;

      expect(
        () => IceConfigurationModel.fromJson(body),
        throwsA(
          isA<ServerApiException>()
              .having(
                (error) => error.debugDetail,
                'debugDetail',
                contains('iceServers[0].urls[0]'),
              )
              .having(
                (error) => '$error',
                'toString',
                isNot(anyOf(contains('hunter2'), contains(testTurnCredential))),
              ),
        ),
      );
    });

    test('nothing on the way prints the credentials or the hosts', () async {
      build([
        _Reply(200, iceResponse(stun: true, turn: [testTurnUdp, testTurnTls])),
      ]);

      final answer = await request() as IceConfigurationIssued;

      for (final printed in [
        '$answer',
        '${answer.issued}',
        '${answer.issued.configuration}',
        '${answer.issued.configuration.iceServers}',
        answer.issued.configuration.summary,
      ]) {
        expect(printed, isNot(contains(testTurnCredential)));
        expect(printed, isNot(contains(testTurnUsername)));
        expect(printed, isNot(contains('example.net')));
      }
      expect(
        answer.issued.configuration.summary,
        '1 STUN, 2 TURN (udp, tls), policy all',
      );
    });
  });
}
