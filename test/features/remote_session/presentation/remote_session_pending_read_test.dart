import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_ended_by.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';

import '../../../fakes/manual_timers.dart';
import '../../../fakes/remote_session_fakes.dart';

/// Prompt 46 (R2 of the Prompt 44 audit): a `/current` read still on the wire
/// must not hold back the next check of a suspended session's authority.
///
/// Before the fix, any read in flight — even one that left before the socket
/// came back, which can never confirm anything — stopped the re-reads: the
/// next one was only scheduled when that read answered, up to the HTTP
/// timeouts (10 s to connect, 15 s to receive) later. Every read here is held
/// by the fake until the test answers it.
void main() {
  late FakeRemoteSessionRepository repository;
  late FakeEndedRemoteSessionStore endedSessionStore;
  late ManualTimers timers;
  late RemoteSessionBloc bloc;
  late List<RemoteSessionState> seen;
  late StreamSubscription<RemoteSessionState> subscription;

  setUp(() {
    repository = FakeRemoteSessionRepository();
    endedSessionStore = FakeEndedRemoteSessionStore();
    timers = ManualTimers();
    bloc = RemoteSessionBloc(
      loadCurrentRemoteSession: LoadCurrentRemoteSession(repository),
      closeRemoteSession: CloseRemoteSession(repository),
      endedSessionStore: endedSessionStore,
      timerFactory: timers.factory,
    );
    seen = [];
    subscription = bloc.stream.listen(seen.add);
  });

  tearDown(() async {
    await subscription.cancel();
    await bloc.close();
  });

  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> channel({required bool up}) async {
    bloc.add(RemoteSessionAuthorityChannelChanged(available: up));
    await settle();
  }

  Future<void> sync() async {
    bloc.add(const RemoteSessionSyncRequested());
    await settle();
  }

  Future<void> elapse(Duration duration) async {
    timers.elapse(duration);
    await settle();
  }

  Future<void> answer(int index, Result<RemoteSession?> result) async {
    repository.heldReads[index].complete(result);
    await settle();
  }

  bool confirmed() {
    final state = bloc.state;
    return state is RemoteSessionLive &&
        state.authority == RemoteSessionAuthority.confirmed;
  }

  bool suspended() {
    final state = bloc.state;
    return state is RemoteSessionLive && state.isSuspended;
  }

  bool everConfirmed() => seen.any(
    (state) =>
        state is RemoteSessionLive &&
        state.authority == RemoteSessionAuthority.confirmed,
  );

  const unavailable = Err<RemoteSession?>(ServerFailure());

  /// ACTIVE and confirmed, then every later read held for the test.
  Future<void> reachConfirmedActive() async {
    await channel(up: true);
    repository.currentResult = activatedRemoteSession;
    await sync();
    expect(confirmed(), isTrue);
    repository.holdReads = true;
  }

  /// The socket dropped and a re-read left while the network was out; it is
  /// still on the wire (read 0).
  Future<void> suspendWithStaleReadOnTheWire() async {
    await reachConfirmedActive();
    await channel(up: false);
    expect(suspended(), isTrue);
    await elapse(const Duration(seconds: 2));
    expect(repository.heldReads, hasLength(1));
  }

  /// The socket is back and its read (read 1) is on the wire.
  Future<void> socketBack() async {
    seen.clear();
    await channel(up: true);
    await sync();
    expect(repository.heldReads, hasLength(2));
  }

  group('a read from before the reconnection', () {
    test('does not hold back the re-read after the reconnection read fails '
        '(R2)', () async {
      await suspendWithStaleReadOnTheWire();
      await socketBack();

      // The reconnection's read reaches a backend that cannot answer.
      await answer(1, unavailable);
      expect(suspended(), isTrue);

      // The first step of the backoff later, the session is read again —
      // whatever became of read 0.
      await elapse(const Duration(seconds: 2));
      expect(repository.heldReads, hasLength(3));

      await answer(2, activatedRemoteSession);
      expect(confirmed(), isTrue);
    });

    test('answering ACTIVE late grants nothing, before or after the fresh '
        'read', () async {
      await suspendWithStaleReadOnTheWire();
      await socketBack();
      await answer(1, unavailable);

      // The stale read answers ACTIVE: it left before the socket came back.
      await answer(0, activatedRemoteSession);
      expect(suspended(), isTrue);
      expect(everConfirmed(), isFalse);

      await elapse(const Duration(seconds: 2));
      expect(repository.heldReads, hasLength(3));
      await answer(2, activatedRemoteSession);
      expect(confirmed(), isTrue);
    });

    test('answering without the session withdraws it, however late (P41 '
        'kept)', () async {
      await suspendWithStaleReadOnTheWire();
      await socketBack();
      await answer(1, unavailable);
      await elapse(const Duration(seconds: 2));

      // Read 0 left after the session was known and found nothing: CLOSED is
      // terminal, so the session is over whatever the order of the answers.
      await answer(0, noRemoteSession);
      expect(bloc.state, isA<RemoteSessionIdle>());

      // The fresh read answering ACTIVE afterwards cannot bring it back.
      await answer(2, activatedRemoteSession);
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));
      expect(everConfirmed(), isFalse);
    });

    test('answering CLOSED withdraws it, however late', () async {
      await suspendWithStaleReadOnTheWire();
      await socketBack();
      await answer(1, unavailable);
      await elapse(const Duration(seconds: 2));

      await answer(
        0,
        Ok<RemoteSession?>(closedSessionBy(RemoteSessionEndedBy.system)),
      );
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));
      await answer(2, activatedRemoteSession);
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));
    });

    test('a 503, a timeout and a null from the stale read change nothing '
        'the fresh read decides', () async {
      await suspendWithStaleReadOnTheWire();
      await socketBack();

      await answer(0, const Err<RemoteSession?>(NetworkFailure()));
      expect(suspended(), isTrue);

      await answer(1, activatedRemoteSession);
      expect(confirmed(), isTrue);
    });
  });

  group('a read of this reconnection that hangs', () {
    test('stops holding back the re-reads after a few seconds', () async {
      await suspendWithStaleReadOnTheWire();
      await answer(0, remoteSessionUnreachable);
      await socketBack();

      // Read 1 — the reconnection's — never answers. A few seconds later the
      // session is read again anyway.
      await elapse(const Duration(seconds: 6));
      expect(repository.heldReads.length, greaterThanOrEqualTo(3));

      await answer(2, activatedRemoteSession);
      expect(confirmed(), isTrue);

      // The hung read answering ACTIVE afterwards changes nothing.
      await answer(1, activatedRemoteSession);
      expect(confirmed(), isTrue);
    });

    test('while it is young, no second read is stacked on it', () async {
      await suspendWithStaleReadOnTheWire();
      await answer(0, remoteSessionUnreachable);
      await socketBack();
      final made = repository.heldReads.length;

      await elapse(const Duration(seconds: 3));
      expect(repository.heldReads, hasLength(made));
    });

    test('re-reads stay bounded while nothing ever answers', () async {
      await suspendWithStaleReadOnTheWire();
      await socketBack();

      // 70 s with every read hanging: at most one new read per few seconds,
      // never a burst.
      for (var i = 0; i < 70; i++) {
        await elapse(const Duration(seconds: 1));
      }
      expect(repository.heldReads.length, lessThanOrEqualTo(2 + 70 ~/ 4 + 1));
      expect(everConfirmed(), isFalse);
    });
  });
}
