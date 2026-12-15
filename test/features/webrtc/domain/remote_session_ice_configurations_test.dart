import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/ice_configuration_source.dart';
import 'package:remote_control_device/features/webrtc/domain/remote_session_ice_configurations.dart';
import 'package:remote_control_device/features/webrtc/domain/repositories/ice_configuration_repository.dart';

import '../../../fakes/device_fakes.dart';
import '../../../fakes/ice_fakes.dart';
import '../../../fakes/manual_timers.dart';
import '../../../fakes/remote_session_fakes.dart';

/// When the backend is asked, what is done while it cannot answer, and which
/// credentials may be used again. Time is moved by hand. The numbers are those
/// of the cases Prompt 49 lists.
void main() {
  const otherSession = 'f81d4fae-7dec-11d0-a765-00a0c91e6bf6';
  const unavailable = IceConfigurationUnavailable();

  late ManualTimers timers;
  late InMemoryDeviceTokenStore tokenStore;
  late FakeIceConfigurationRepository repository;
  late List<String> logs;
  late RemoteSessionIceConfigurations source;

  void build(
    List<IceConfigurationAnswer> answers, {
    WebRtcIceConfiguration whenBackendHasNone =
        const WebRtcIceConfiguration.none(),
  }) {
    timers = ManualTimers();
    tokenStore = InMemoryDeviceTokenStore()..save(testDeviceJwt);
    repository = FakeIceConfigurationRepository(answers);
    logs = [];
    source = RemoteSessionIceConfigurations(
      repository: repository,
      tokenStore: tokenStore,
      whenBackendHasNone: whenBackendHasNone,
      elapsed: () => timers.now,
      timerFactory: timers.factory,
      log: logs.add,
    );
  }

  /// Lets an `obtain` run to its end, moving the clock through every wait.
  Future<IceConfigurationOutcome> finish(
    Future<IceConfigurationOutcome> pending,
  ) async {
    IceConfigurationOutcome? outcome;
    unawaited(pending.then((value) => outcome = value));
    for (var step = 0; step < 50 && outcome == null; step++) {
      await pumpEventQueue();
      if (outcome == null && timers.pending.isNotEmpty) timers.fireNext();
    }
    return outcome!;
  }

  Future<IceConfigurationOutcome> obtain([String? sessionId]) =>
      finish(source.obtain(sessionId ?? testRemoteSessionId));

  group('asking', () {
    test('15. a first negotiation makes one request', () async {
      build([issuedTurn()]);

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));

      expect(repository.requests.single.remoteSessionId, testRemoteSessionId);
    });

    test('16. every later one asks again, and uses the new answer', () async {
      build([
        issuedTurn(credential: 'first'),
        issuedTurn(credential: 'second'),
      ]);

      await obtain();
      expect(
        await obtain(),
        IceConfigurationReady(turnConfiguration('second')),
      );

      expect(repository.requests, hasLength(2));
    });

    test('46. nothing is asked by the passing of time', () async {
      build([issuedTurn(ttl: const Duration(minutes: 5))]);
      await obtain();

      expect(timers.pending, isEmpty);
      timers.elapse(const Duration(hours: 3));
      await pumpEventQueue();

      expect(repository.requests, hasLength(1));
    });

    test('45. two negotiations of one session share the request', () async {
      build([issuedTurn()]);
      repository.hold = true;

      final first = source.obtain(testRemoteSessionId);
      final second = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      expect(repository.requests, hasLength(1));

      repository.requests.single.answer(issuedTurn());
      expect(await first, IceConfigurationReady(turnConfiguration()));
      expect(await second, IceConfigurationReady(turnConfiguration()));
    });

    test('18. another session never shares it', () async {
      build([issuedTurn()]);
      repository.hold = true;

      final first = source.obtain(testRemoteSessionId);
      final second = source.obtain(otherSession);
      await pumpEventQueue();

      expect(await first, const IceConfigurationAbandoned());
      expect(repository.requests.first.isAbandoned, isTrue);
      repository.requests.last.answer(
        issuedTurn(credential: 'other', remoteSessionId: otherSession),
      );
      expect(await second, IceConfigurationReady(turnConfiguration('other')));
    });

    test('38. nor does one made under another enrollment', () async {
      build([issuedTurn()]);
      repository.hold = true;

      final before = source.obtain(testRemoteSessionId);
      tokenStore
        ..clear()
        ..save(testRenewedDeviceJwt);
      final after = source.obtain(testRemoteSessionId);
      await pumpEventQueue();

      expect(await before, const IceConfigurationAbandoned());
      expect(repository.requests, hasLength(2));
      repository.requests.last.answer(issuedTurn(credential: 'new identity'));
      expect(
        await after,
        IceConfigurationReady(turnConfiguration('new identity')),
      );
    });
  });

  group('a backend that cannot answer', () {
    for (final (name, answer) in [
      ('27–30. no network, a timeout or a 5xx', unavailable),
      ('12. a malformed response', const IceConfigurationMalformed()),
    ]) {
      test('$name: asked again, and the next answer is used', () async {
        build([answer, answer, issuedTurn()]);

        expect(await obtain(), IceConfigurationReady(turnConfiguration()));

        expect(repository.requests, hasLength(3));
        // 0.5 s and 1 s: the first two steps of the backoff.
        expect(timers.now, const Duration(milliseconds: 1500));
      });
    }

    test('a failure that lasts ends within the budget, with nothing', () async {
      build([unavailable]);

      expect(await obtain(), const IceConfigurationNotObtained());

      expect(repository.requests, hasLength(6));
      expect(
        timers.now,
        lessThan(RemoteSessionIceConfigurations.defaultBudget),
      );
      expect(timers.pending, isEmpty);
    });

    test('29. a request nobody answers is cut, and another one made', () async {
      build([issuedTurn()]);
      repository.hold = true;

      final pending = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      timers.elapse(RemoteSessionIceConfigurations.defaultAttemptTimeout);
      await pumpEventQueue();
      expect(repository.requests.single.isAbandoned, isTrue);

      timers.elapse(const Duration(milliseconds: 500));
      await pumpEventQueue();
      expect(repository.requests, hasLength(2));
      repository.requests.last.answer(issuedTurn());
      expect(await pending, IceConfigurationReady(turnConfiguration()));
    });

    test('17. what a cut request answers later is not used', () async {
      build([issuedTurn()]);
      repository.hold = true;

      final pending = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      timers.elapse(const Duration(milliseconds: 3500));
      await pumpEventQueue();
      timers.elapse(const Duration(milliseconds: 500));
      await pumpEventQueue();
      repository.requests.first.answer(issuedTurn(credential: 'late'));
      await pumpEventQueue();
      repository.requests.last.answer(issuedTurn(credential: 'current'));

      expect(
        await pending,
        IceConfigurationReady(turnConfiguration('current')),
      );
    });

    test(
      'and never takes longer than its budget, hanging every time',
      () async {
        build([issuedTurn()]);
        repository.hold = true;

        expect(await obtain(), const IceConfigurationNotObtained());

        expect(
          timers.now,
          lessThanOrEqualTo(RemoteSessionIceConfigurations.defaultBudget),
        );
        expect(repository.requests.every((sent) => sent.isAbandoned), isTrue);
      },
    );

    test('31. the negotiation after the network came back asks anew', () async {
      build([unavailable]);
      await obtain();
      repository.answers = [issuedTurn()];

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
    });
  });

  group('26. a 429', () {
    const limited = IceConfigurationUnavailable(
      retryAfter: Duration(seconds: 3),
    );

    test('is waited for as long as the backend asked', () async {
      build([limited, issuedTurn()]);

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
      expect(timers.now, const Duration(seconds: 3));
      expect(repository.requests, hasLength(2));
    });

    test('is not waited for when the negotiation cannot', () async {
      build([
        const IceConfigurationUnavailable(retryAfter: Duration(seconds: 10)),
      ]);

      expect(await obtain(), const IceConfigurationNotObtained());
      expect(timers.now, Duration.zero);
      expect(repository.requests, hasLength(1));
    });

    test('also holds back the next negotiation', () async {
      build([
        const IceConfigurationUnavailable(retryAfter: Duration(seconds: 10)),
        issuedTurn(),
      ]);
      await obtain();
      timers.elapse(const Duration(seconds: 6));

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
      expect(timers.now, const Duration(seconds: 10));
      expect(repository.requests, hasLength(2));
    });

    test('a wait that makes no sense does not silence the tablet', () async {
      build([
        const IceConfigurationUnavailable(retryAfter: Duration(days: 1)),
        issuedTurn(),
      ]);
      await obtain();
      timers.elapse(const Duration(seconds: 30));

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
    });

    test('is not waited for with valid credentials at hand', () async {
      build([issuedTurn(), limited]);
      await obtain();

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
      expect(timers.now, Duration.zero);

      // Nor is a request made that the backend already said it will refuse.
      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
      expect(repository.requests, hasLength(2));
    });
  });

  group('credentials issued before', () {
    const hour = Duration(hours: 1);

    test('32. still valid: used when the backend cannot answer', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      timers.elapse(const Duration(minutes: 30));

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
      // At once: there is nothing to gain by insisting first.
      expect(timers.now, const Duration(minutes: 30));
      expect(repository.requests, hasLength(2));
    });

    test('33. expired: never used', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      timers.elapse(hour);

      expect(await obtain(), const IceConfigurationNotObtained());
    });

    test('34. about to expire: not used either', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      timers.elapse(hour - RemoteSessionIceConfigurations.defaultReuseMargin);

      expect(await obtain(), const IceConfigurationNotObtained());
    });

    test('just short of that, used', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      timers.elapse(
        hour -
            RemoteSessionIceConfigurations.defaultReuseMargin -
            const Duration(milliseconds: 1),
      );

      expect(await obtain(), isA<IceConfigurationReady>());
    });

    test('the time the request took counts against them', () async {
      build([issuedTurn()]);
      repository.hold = true;
      final pending = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      // Issued somewhere in these two seconds; the worst case is the first.
      timers.elapse(const Duration(seconds: 2));
      repository.requests.single.answer(issuedTurn());
      await pending;
      repository
        ..hold = false
        ..answers = [unavailable];
      timers.elapse(
        hour -
            RemoteSessionIceConfigurations.defaultReuseMargin -
            const Duration(seconds: 2),
      );

      expect(await obtain(), const IceConfigurationNotObtained());
    });

    test(
      '35. after 90 minutes connected, the recovery gets new ones',
      () async {
        build([
          issuedTurn(credential: 'old'),
          issuedTurn(credential: 'renewed'),
        ]);
        await obtain();
        timers.elapse(const Duration(minutes: 90));
        expect(repository.requests, hasLength(1));

        expect(
          await obtain(),
          IceConfigurationReady(turnConfiguration('renewed')),
        );
      },
    );

    test('18. are not used in another session', () async {
      build([issuedTurn(), unavailable]);
      await obtain();

      expect(await obtain(otherSession), const IceConfigurationNotObtained());
    });

    test('36. are not used after the authorisation was withdrawn', () async {
      build([issuedTurn(), const IceConfigurationWithdrawn()]);
      await obtain();
      tokenStore.clear();

      expect(await obtain(), const IceConfigurationNotObtained());
      expect(repository.requests, hasLength(2));
    });

    test('38. nor by the identity enrolled after it', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      tokenStore
        ..clear()
        ..save(testRenewedDeviceJwt);

      expect(await obtain(), const IceConfigurationNotObtained());
    });

    test('39. are forgotten when their session is over', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      source.keepOnly(null);

      expect(await obtain(), const IceConfigurationNotObtained());
    });

    test('are kept while their session is the live one', () async {
      build([issuedTurn(), unavailable]);
      await obtain();
      source.keepOnly(testRemoteSessionId);

      expect(await obtain(), isA<IceConfigurationReady>());
    });

    test('a refusal ends them', () async {
      build([
        issuedTurn(),
        const IceConfigurationRefused(IceConfigurationRefusal.sessionClosed),
        unavailable,
      ]);
      await obtain();
      expect(
        await obtain(),
        const IceConfigurationDenied(IceConfigurationRefusal.sessionClosed),
      );

      expect(await obtain(), const IceConfigurationNotObtained());
    });
  });

  group('a refusal', () {
    for (final refusal in IceConfigurationRefusal.values) {
      test('21, 23–25. ${refusal.name} is final: not asked again', () async {
        build([IceConfigurationRefused(refusal)]);

        expect(await obtain(), IceConfigurationDenied(refusal));
        expect(repository.requests, hasLength(1));
        expect(timers.pending, isEmpty);
      });
    }

    test('valid credentials do not stand in for it', () async {
      build([
        issuedTurn(),
        const IceConfigurationRefused(IceConfigurationRefusal.notFound),
      ]);
      await obtain();

      expect(
        await obtain(),
        const IceConfigurationDenied(IceConfigurationRefusal.notFound),
      );
    });
  });

  group('giving up', () {
    test('cancels the request and answers at once', () async {
      build([issuedTurn()]);
      repository.hold = true;

      final pending = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      source.abandon();

      expect(await pending, const IceConfigurationAbandoned());
      await pumpEventQueue();
      expect(repository.requests.single.isAbandoned, isTrue);
      expect(timers.pending, isEmpty);
    });

    test('ends a wait between attempts, and nothing more is sent', () async {
      build([unavailable]);

      final pending = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      expect(timers.pending, hasLength(1));
      source.abandon();

      expect(await pending, const IceConfigurationAbandoned());
      timers.elapse(const Duration(minutes: 1));
      await pumpEventQueue();
      expect(repository.requests, hasLength(1));
    });

    test('44. what arrives afterwards is not kept', () async {
      build([issuedTurn()]);
      repository.hold = true;
      final pending = source.obtain(testRemoteSessionId);
      await pumpEventQueue();
      source.abandon();
      await pending;
      repository.requests.single.answer(issuedTurn());
      await pumpEventQueue();
      repository
        ..hold = false
        ..answers = [unavailable];

      expect(await obtain(), const IceConfigurationNotObtained());
    });

    test('a session that ends takes its request with it', () async {
      build([issuedTurn()]);
      repository.hold = true;
      final pending = source.obtain(testRemoteSessionId);
      source.keepOnly(testRemoteSessionId);
      await pumpEventQueue();
      expect(repository.requests.single.isAbandoned, isFalse);

      source.keepOnly(null);
      expect(await pending, const IceConfigurationAbandoned());
    });

    test('with nothing to give up does nothing', () {
      build([issuedTurn()]);
      source
        ..abandon()
        ..keepOnly(null);
      expect(logs, isEmpty);
    });
  });

  group('47. a backend with nothing configured', () {
    final static = WebRtcIceConfiguration.fromStunUrl('stun:dev.example.org');

    test('gives host candidates only, as before', () async {
      build([issuedWithoutServers()]);

      expect(
        await obtain(),
        const IceConfigurationReady(WebRtcIceConfiguration.none()),
      );
    });

    test('lets the development STUN server be used', () async {
      build([issuedWithoutServers()], whenBackendHasNone: static);

      expect(await obtain(), IceConfigurationReady(static));
    });

    test('a single server of the backend leaves it out', () async {
      build([issuedTurn()], whenBackendHasNone: static);

      expect(await obtain(), IceConfigurationReady(turnConfiguration()));
    });

    test('and it never covers for an answer that did not come', () async {
      build([unavailable], whenBackendHasNone: static);
      expect(await obtain(), const IceConfigurationNotObtained());

      build([
        const IceConfigurationRefused(IceConfigurationRefusal.notFound),
      ], whenBackendHasNone: static);
      expect(await obtain(), isA<IceConfigurationDenied>());

      build([const IceConfigurationMalformed()], whenBackendHasNone: static);
      expect(await obtain(), const IceConfigurationNotObtained());
    });
  });

  test('41. the log never carries a secret or a host', () async {
    build([
      unavailable,
      issuedTurn(),
      const IceConfigurationUnavailable(retryAfter: Duration(seconds: 3)),
      const IceConfigurationMalformed(),
      const IceConfigurationRefused(IceConfigurationRefusal.sessionClosed),
    ]);
    for (var i = 0; i < 4; i++) {
      await obtain();
      timers.elapse(const Duration(seconds: 5));
    }
    final printed = logs.join('\n');

    expect(printed, contains('1 STUN, 2 TURN (udp, tcp)'));
    expect(printed, contains('valid for 3600 s'));
    expect(printed, isNot(contains(testTurnCredential)));
    expect(printed, isNot(contains(testTurnUsername)));
    expect(printed, isNot(contains('example.net')));
    expect(printed, isNot(contains(testDeviceJwt)));
  });

  test('an exception on the way is not a configuration', () async {
    build([issuedTurn()]);
    final failing = RemoteSessionIceConfigurations(
      repository: _ThrowingRepository(),
      tokenStore: tokenStore,
      elapsed: () => timers.now,
      timerFactory: timers.factory,
      log: logs.add,
    );

    expect(
      await finish(failing.obtain(testRemoteSessionId)),
      const IceConfigurationNotObtained(),
    );
    expect(logs.join(), isNot(contains('secret')));
  });
}

class _ThrowingRepository implements IceConfigurationRepository {
  @override
  Future<IceConfigurationAnswer> request(
    String remoteSessionId, {
    required Future<void> abandoned,
  }) async => throw StateError('secret');
}
