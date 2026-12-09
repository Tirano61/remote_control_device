import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_ended_by.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_status.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';

import '../../../fakes/manual_timers.dart';
import '../../../fakes/remote_session_fakes.dart';
import '../../../fakes/support_fakes.dart';

Duration s(num value) => Duration(milliseconds: (value * 1000).round());

const Err<RemoteSession?> http503 = Err<RemoteSession?>(
  ServerFailure(debugDetail: '503', statusCode: 503),
);
const Err<RemoteSession?> http500 = Err<RemoteSession?>(
  ServerFailure(debugDetail: '500', statusCode: 500),
);
const Err<RemoteSession?> timeout = Err<RemoteSession?>(
  NetworkFailure(debugDetail: 'connectionTimeout'),
);

/// A second session, as `remote-session:created` would announce it for a new
/// assistance.
const RemoteSession otherConnectingSession = RemoteSession(
  id: testOtherRemoteSessionId,
  supportRequestId: testSupportRequestId,
  status: RemoteSessionStatus.connecting,
  technician: testRemoteSessionTechnician,
);
const RemoteSession otherActiveSession = RemoteSession(
  id: testOtherRemoteSessionId,
  supportRequestId: testSupportRequestId,
  status: RemoteSessionStatus.active,
  technician: testRemoteSessionTechnician,
);

/// Prompt 47: `remote-session:active` arrives for the session held in
/// CONNECTING, the read it causes fails, the socket stays up and nothing else
/// happens. Before the fix the tablet stayed CONNECTING — no control — until
/// another cue (seen on the T10A in Prompt 46: a 10 s connect timeout).
///
/// The fix re-reads the session on the suspension's own backoff until a read
/// that left after the cue reaches the backend. Nothing about it grants
/// anything: every answer is still weighed by the Prompt 41 rules.
void main() {
  late FakeRemoteSessionRepository repository;
  late FakeEndedRemoteSessionStore endedSessionStore;
  late ManualTimers timers;
  late RemoteSessionBloc bloc;
  late List<RemoteSessionState> seen;
  late StreamSubscription<RemoteSessionState> subscription;

  RemoteSessionBloc build(FakeEndedRemoteSessionStore store) =>
      RemoteSessionBloc(
        loadCurrentRemoteSession: LoadCurrentRemoteSession(repository),
        closeRemoteSession: CloseRemoteSession(repository),
        endedSessionStore: store,
        timerFactory: timers.factory,
      );

  setUp(() {
    repository = FakeRemoteSessionRepository();
    endedSessionStore = FakeEndedRemoteSessionStore();
    timers = ManualTimers();
    bloc = build(endedSessionStore);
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

  Future<void> elapse(Duration duration) async {
    timers.elapse(duration);
    await settle();
  }

  Future<void> channel({required bool up}) async {
    bloc.add(RemoteSessionAuthorityChannelChanged(available: up));
    await settle();
  }

  Future<void> sync() async {
    bloc.add(const RemoteSessionSyncRequested());
    await settle();
  }

  bool confirmedActive() {
    final state = bloc.state;
    return state is RemoteSessionActive &&
        state.authority == RemoteSessionAuthority.confirmed;
  }

  bool confirmedConnecting() {
    final state = bloc.state;
    return state is RemoteSessionConnecting &&
        state.authority == RemoteSessionAuthority.confirmed;
  }

  bool everActive() => seen.any((state) => state is RemoteSessionActive);

  /// Socket up, the session read CONNECTING and confirmed: the screen may be
  /// shared, no command runs.
  Future<void> reachConfirmedConnecting() async {
    await channel(up: true);
    repository.currentResult = connectingRemoteSession;
    await sync();
    expect(confirmedConnecting(), isTrue);
    seen.clear();
  }

  Future<void> activationAnnounced([String id = testRemoteSessionId]) async {
    bloc.add(RemoteSessionActivationAnnounced(id));
    await settle();
  }

  Future<void> creationAnnounced([String id = testRemoteSessionId]) async {
    bloc.add(RemoteSessionAnnounced(id));
    await settle();
  }

  /// Every read from now on fails with [failure]; the activation is
  /// announced and its read fails.
  Future<void> activationReadFails([
    Result<RemoteSession?> failure = http503,
  ]) async {
    await reachConfirmedConnecting();
    repository.currentResult = failure;
    await activationAnnounced();
    expect(confirmedConnecting(), isTrue);
  }

  /// No read leaves for [duration].
  Future<void> expectNoReadsFor(Duration duration) async {
    final before = repository.currentCount;
    await elapse(duration);
    expect(repository.currentCount, before, reason: 'no read expected');
  }

  group('reproduction: the read caused by remote-session:active fails', () {
    final failures = <String, Result<RemoteSession?>>{
      '503': http503,
      '500': http500,
      'network timeout': timeout,
    };
    for (final MapEntry(key: name, value: failure) in failures.entries) {
      test('$name, no other event: the activation is read again and '
          'confirmed', () async {
        await reachConfirmedConnecting();
        repository.currentQueue.add(failure);
        repository.currentResult = activatedRemoteSession;
        final before = repository.currentCount;

        await activationAnnounced();
        expect(repository.currentCount, before + 1);
        expect(bloc.state, isA<RemoteSessionConnecting>());

        // No event, no reconnection: only time passes.
        await elapse(s(30));
        expect(
          repository.currentCount,
          greaterThan(before + 1),
          reason: 'the failed activation read must be retried',
        );
        expect(confirmedActive(), isTrue);
      });
    }

    test('held read (never answers), no other event: another read leaves '
        'and confirms', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;

      await activationAnnounced();
      expect(repository.heldReads, hasLength(1));

      await elapse(s(30));
      expect(
        repository.heldReads.length,
        greaterThan(1),
        reason: 'a read that does not answer must not stall the activation',
      );
      repository.heldReads.last.complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);
    });
  });

  group('policy', () {
    test('backoff 2, 4, 8 s, then every 8 s; the first read that goes '
        'through confirms', () async {
      await activationReadFails();
      final first = repository.currentCount;

      await elapse(s(1.9));
      expect(repository.currentCount, first, reason: 'not before 2 s');
      await elapse(s(0.1));
      expect(repository.currentCount, first + 1, reason: 'at 2 s');
      await elapse(s(3.9));
      expect(repository.currentCount, first + 1);
      await elapse(s(0.1));
      expect(repository.currentCount, first + 2, reason: 'at 6 s (+4)');
      await elapse(s(8));
      expect(repository.currentCount, first + 3, reason: 'at 14 s (+8)');
      await elapse(s(8));
      expect(repository.currentCount, first + 4, reason: 'at 22 s (+8)');

      repository.currentResult = activatedRemoteSession;
      await elapse(s(8));
      expect(confirmedActive(), isTrue);
      await expectNoReadsFor(s(60));
    });

    test('two consecutive errors, then ACTIVE: confirmed, retries stop',
        () async {
      await reachConfirmedConnecting();
      repository.currentQueue.addAll([http503, timeout]);
      repository.currentResult = activatedRemoteSession;

      await activationAnnounced();
      await elapse(s(2));
      expect(confirmedConnecting(), isTrue, reason: 'second error');
      await elapse(s(4));
      expect(confirmedActive(), isTrue);
      await expectNoReadsFor(s(60));
    });

    test('until a read goes through: CONNECTING, never ACTIVE, nothing '
        'granted', () async {
      await activationReadFails(http500);
      await elapse(s(60));
      expect(confirmedConnecting(), isTrue);
      expect(everActive(), isFalse);
    });

    test('the budget: no read after 135 s; the state is kept as it was (no '
        'grant, nothing ended); the next cue reads again', () async {
      await activationReadFails();
      await elapse(RemoteSessionBloc.defaultCueRetryBudget);
      final count = repository.currentCount;
      // At most the backoff steps that fit in the budget.
      expect(count, lessThanOrEqualTo(2 + 1 + 1 + 17));

      await expectNoReadsFor(s(300));
      expect(confirmedConnecting(), isTrue);
      expect(repository.closedIds, isEmpty);
      expect(timers.pending, isEmpty, reason: 'nothing left scheduled');

      repository.currentResult = activatedRemoteSession;
      await activationAnnounced();
      expect(confirmedActive(), isTrue);
    });

    test('a read that hangs: after 4 s it stops holding the re-reads back; '
        'the next leaves 2 s later; never more than 3 on the wire', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      expect(repository.heldReads, hasLength(1));

      await elapse(s(5.9));
      expect(repository.heldReads, hasLength(1));
      await elapse(s(0.1));
      expect(repository.heldReads, hasLength(2), reason: '4 s + 2 s');

      // Nothing answers for a minute.
      for (var i = 0; i < 60; i++) {
        await elapse(s(1));
        final onTheWire = repository.heldReads
            .where((read) => !read.isCompleted)
            .length;
        expect(onTheWire, lessThanOrEqualTo(3));
      }
      expect(repository.heldReads, hasLength(3));

      // The newest goes through.
      repository.heldReads.last.complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);
    });

    test('a plain sync that fails on Idle starts no polling (no candidate)',
        () async {
      await channel(up: true);
      repository.currentResult = noRemoteSession;
      await sync();
      expect(bloc.state, isA<RemoteSessionIdle>());

      repository.currentResult = http503;
      await sync();
      await expectNoReadsFor(s(300));
    });
  });

  group('answers to the re-read', () {
    test('CONNECTING: the backend decides; nothing granted, no more reads',
        () async {
      await activationReadFails();
      repository.currentResult = connectingRemoteSession;
      await elapse(s(2));
      expect(confirmedConnecting(), isTrue);
      await expectNoReadsFor(s(120));
      expect(everActive(), isFalse);
    });

    test('null: the session is over, Idle, no more reads', () async {
      await activationReadFails();
      repository.currentResult = noRemoteSession;
      await elapse(s(2));
      expect(bloc.state, isA<RemoteSessionIdle>());
      await expectNoReadsFor(s(120));
    });

    test('CLOSED: never live, no more reads', () async {
      await activationReadFails();
      repository.currentResult = Ok<RemoteSession?>(
        closedSessionBy(RemoteSessionEndedBy.system),
      );
      await elapse(s(2));
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));
      await expectNoReadsFor(s(120));
    });

    test('another session live: the held one is over, the new one is read '
        'like any other (CONNECTING, never active through this cue)',
        () async {
      await activationReadFails();
      repository.currentResult = const Ok<RemoteSession?>(
        otherConnectingSession,
      );
      await elapse(s(2));
      final state = bloc.state;
      expect(state, isA<RemoteSessionConnecting>());
      expect((state as RemoteSessionLive).session.id, testOtherRemoteSessionId);
      await expectNoReadsFor(s(120));
    });

    test('an old answer and a new one: the cue read hangs, the re-read '
        'confirms ACTIVE, the old read answers CONNECTING late: nothing '
        'changes', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      await elapse(s(6));
      expect(repository.heldReads, hasLength(2));

      repository.heldReads[1].complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);

      repository.heldReads[0].complete(connectingRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);
    });

    test('the old read failing late changes nothing either', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      await elapse(s(6));
      repository.heldReads[1].complete(activatedRemoteSession);
      await settle();

      repository.heldReads[0].complete(http503);
      await settle();
      expect(confirmedActive(), isTrue);
      expect(repository.heldReads, hasLength(2), reason: 'no new read');
    });

    test('a read that left before the cue settles nothing: its ACTIVE (or '
        'CONNECTING) still leaves the cue pending', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      // A read on its way before the event (a sync from REINTENTAR, say).
      await sync();
      await activationAnnounced();
      expect(repository.heldReads, hasLength(2));

      // The early read answers CONNECTING: served before the activation.
      repository.heldReads[0].complete(connectingRemoteSession);
      await settle();
      // The cue read fails: the cue is still pending, a re-read follows.
      repository.heldReads[1].complete(http503);
      await settle();
      await elapse(s(2));
      expect(repository.heldReads, hasLength(3));
      repository.heldReads[2].complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);
    });
  });

  group('refused, not failed: not repeated', () {
    final refusals = <String, Failure>{
      '401 that survived the renewal': const AuthFailure(debugDetail: '401'),
      'credential rejected at the renewal': const CredentialRejectedFailure(),
      '403': const ServerFailure(debugDetail: '403', statusCode: 403),
      '400': const ValidationFailure(),
      '404': const NotFoundFailure(),
      '409': const ConflictFailure(),
      'another 4xx (410)': const ServerFailure(statusCode: 410),
      'a storage failure': const StorageFailure(),
    };
    for (final MapEntry(key: name, value: failure) in refusals.entries) {
      test('$name: no re-read; CONNECTING kept, nothing granted', () async {
        await activationReadFails(Err<RemoteSession?>(failure));
        await expectNoReadsFor(s(140));
        expect(confirmedConnecting(), isTrue);
        expect(everActive(), isFalse);
      });
    }

    final transient = <String, Failure>{
      '408': const ServerFailure(statusCode: 408),
      '429': const ServerFailure(statusCode: 429),
      '502': const ServerFailure(statusCode: 502),
      'a body that could not be read': const ServerFailure(),
      'a 401 whose renewal could not reach the backend': const NetworkFailure(
        debugDetail: 'renewal: connectionError',
      ),
    };
    for (final MapEntry(key: name, value: failure) in transient.entries) {
      test('$name: re-read', () async {
        await activationReadFails(Err<RemoteSession?>(failure));
        repository.currentResult = activatedRemoteSession;
        await elapse(s(2));
        expect(confirmedActive(), isTrue);
      });
    }

    test('after a refusal, a new activation event reads again', () async {
      await activationReadFails(
        const Err<RemoteSession?>(ServerFailure(statusCode: 403)),
      );
      await expectNoReadsFor(s(10));
      repository.currentResult = activatedRemoteSession;
      await activationAnnounced();
      expect(confirmedActive(), isTrue);
    });
  });

  group('what ends the re-reads', () {
    test('FINALIZAR during the retries: ended at once, one close, no '
        're-read; a late ACTIVE reopens nothing', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      repository.heldReads[0].complete(http503);
      await settle();

      bloc.add(const RemoteSessionCloseRequested());
      await settle();
      // Ended at once; the fake close confirms it CLOSED straight away.
      expect(seen.whereType<RemoteSessionEndedLocally>(), isNotEmpty);
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));
      expect(repository.closedIds, [testRemoteSessionId]);
      // The close's own confirmation read (contract) is the only read.
      final reads = repository.heldReads.length;
      for (final read in repository.heldReads) {
        if (!read.isCompleted) read.complete(noRemoteSession);
      }
      await settle();
      await elapse(s(140));
      expect(repository.heldReads, hasLength(reads));
      expect(everActive(), isFalse);
    });

    test('FINALIZAR while the cue read is on the wire: its ACTIVE answer '
        'reopens nothing', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();

      bloc.add(const RemoteSessionCloseRequested());
      await settle();
      repository.heldReads[0].complete(activatedRemoteSession);
      await settle();
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));
      expect(everActive(), isFalse);
    });

    test('remote-session:closed (SYSTEM) during the retries: withdrawn, no '
        're-read, a late ACTIVE is ignored', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      repository.heldReads[0].complete(http503);
      await settle();
      await elapse(s(2));
      expect(repository.heldReads, hasLength(2));

      bloc.add(
        const RemoteSessionClosureAnnounced(
          testRemoteSessionId,
          endedBy: RemoteSessionEndedBy.system,
        ),
      );
      await settle();
      expect(bloc.state, isA<RemoteSessionClosedRemotely>());
      // The re-read on the wire answers ACTIVE: served before the close.
      repository.heldReads[1].complete(activatedRemoteSession);
      await settle();
      expect(bloc.state, isNot(isA<RemoteSessionLive>()));

      final reads = repository.heldReads.length; // + the closure's own read
      for (final read in repository.heldReads) {
        if (!read.isCompleted) read.complete(http503);
      }
      await settle();
      await elapse(s(140));
      expect(repository.heldReads, hasLength(reads));
      expect(everActive(), isFalse);
    });

    test('the CONNECTING TTL: the backend closes it at 120 s; the next '
        're-read finds no session and stops', () async {
      // Announced by its creation, the first read fails.
      await channel(up: true);
      repository.currentResult = noRemoteSession;
      await sync();
      repository.currentResult = http503;
      await creationAnnounced();
      expect(bloc.state, isA<RemoteSessionIdle>());

      await elapse(s(118));
      expect(bloc.state, isA<RemoteSessionIdle>());
      // The TTL closed it: /current answers again, with nothing.
      repository.currentResult = noRemoteSession;
      await elapse(s(8));
      expect(bloc.state, isA<RemoteSessionIdle>());
      expect(seen.whereType<RemoteSessionLive>(), isEmpty);
      await expectNoReadsFor(s(120));
    });

    test('the identity reset during the retries: Initial, no read after',
        () async {
      await activationReadFails();
      bloc.add(const RemoteSessionResetRequested());
      await settle();
      expect(bloc.state, isA<RemoteSessionInitial>());
      await expectNoReadsFor(s(140));
    });

    test('the bloc closed with a re-read scheduled: nothing fires', () async {
      await activationReadFails();
      final reads = repository.currentCount;
      await bloc.close();
      timers.elapse(s(140));
      await settle();
      expect(repository.currentCount, reads);
    });
  });

  group('cues and generations', () {
    test('a duplicate activation while the cue read is young adds no read',
        () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      await activationAnnounced();
      await activationAnnounced();
      expect(repository.heldReads, hasLength(1));
      repository.heldReads[0].complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);
    });

    test('a duplicate after the failure reads at once; the budget is not '
        'extended by it', () async {
      await activationReadFails();
      await elapse(s(100));
      final before = repository.currentCount;
      await activationAnnounced();
      expect(repository.currentCount, before + 1);
      // 135 s after the first cue, not after the duplicate.
      await elapse(s(35));
      await expectNoReadsFor(s(200));
    });

    test('an activation of another session than the one held: no read, no '
        'retry', () async {
      await reachConfirmedConnecting();
      repository.currentResult = http503;
      await activationAnnounced(testOtherRemoteSessionId);
      await expectNoReadsFor(s(140));
    });

    test('the socket drops and comes back during the retries: suspended, the '
        'old epoch\'s re-read confirms nothing, the read after the return '
        'does', () async {
      await reachConfirmedConnecting();
      repository.holdReads = true;
      await activationAnnounced();
      repository.heldReads[0].complete(http503);
      await settle();

      await channel(up: false);
      expect((bloc.state as RemoteSessionLive).isSuspended, isTrue);
      await elapse(s(2));
      // A re-read left while the socket was down (read 1).
      expect(repository.heldReads, hasLength(2));

      await channel(up: true);
      await sync(); // the coordinator's read after the reconnection (read 2)
      expect(repository.heldReads, hasLength(3));

      // The read from the old epoch answers ACTIVE: no authority from it.
      repository.heldReads[1].complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isFalse);

      repository.heldReads[2].complete(activatedRemoteSession);
      await settle();
      expect(confirmedActive(), isTrue);
      await elapse(s(60));
      expect(repository.heldReads, hasLength(3), reason: 'nothing more');
    });

    test('a reconnection while a re-read is scheduled: the old timer is '
        'dropped, the backoff restarts; the reconnection read failing is '
        'retried', () async {
      await activationReadFails();
      final before = repository.currentCount;
      await elapse(s(1));
      await channel(up: false);
      await channel(up: true);
      await sync(); // fails (503)
      expect(repository.currentCount, before + 1);

      // The suspended session and the cue share one chain: one read per step.
      await elapse(s(2));
      expect(repository.currentCount, before + 2);
      repository.currentResult = activatedRemoteSession;
      await elapse(s(4));
      expect(confirmedActive(), isTrue);
      await expectNoReadsFor(s(60));
    });
  });

  group('a new assistance', () {
    test('remote-session:created whose read fails: re-read, CONNECTING '
        'confirmed, then its activation the same way', () async {
      await channel(up: true);
      repository.currentResult = noRemoteSession;
      await sync();
      repository.currentResult = http503;
      await creationAnnounced();
      expect(bloc.state, isA<RemoteSessionIdle>());

      repository.currentResult = connectingRemoteSession;
      await elapse(s(2));
      expect(confirmedConnecting(), isTrue);

      repository.currentResult = timeout;
      await activationAnnounced();
      repository.currentResult = activatedRemoteSession;
      await elapse(s(2));
      expect(confirmedActive(), isTrue);
    });

    test('after a session closed, the next one recovers its activation too',
        () async {
      await activationReadFails();
      bloc.add(
        const RemoteSessionClosureAnnounced(
          testRemoteSessionId,
          endedBy: RemoteSessionEndedBy.technician,
        ),
      );
      repository.currentResult = noRemoteSession;
      await settle();
      expect(bloc.state, isA<RemoteSessionIdle>());

      repository.currentResult = const Ok<RemoteSession?>(
        otherConnectingSession,
      );
      await creationAnnounced(testOtherRemoteSessionId);
      expect(confirmedConnecting(), isTrue);

      repository.currentResult = http503;
      await activationAnnounced(testOtherRemoteSessionId);
      repository.currentResult = const Ok<RemoteSession?>(otherActiveSession);
      await elapse(s(2));
      expect(confirmedActive(), isTrue);
      expect(
        (bloc.state as RemoteSessionLive).session.id,
        testOtherRemoteSessionId,
      );
    });
  });

  group('persistence (Prompt 45 kept)', () {
    test('the held record cannot be written: the re-read answering ACTIVE '
        'does not confirm; once written, it does', () async {
      await channel(up: true);
      repository.currentResult = noRemoteSession;
      await sync();
      endedSessionStore.failingWrites = true;
      repository.currentResult = http503;
      await creationAnnounced();

      repository.currentResult = activatedRemoteSession;
      await elapse(s(2));
      expect(bloc.state, isA<RemoteSessionActive>());
      expect((bloc.state as RemoteSessionLive).isSuspended, isTrue);

      endedSessionStore.failingWrites = false;
      await elapse(s(4));
      expect(confirmedActive(), isTrue);
    });

    test('a session an earlier run took part in: its activation is ignored, '
        'nothing is re-read for it', () async {
      final store = FakeEndedRemoteSessionStore()..held = testRemoteSessionId;
      await subscription.cancel();
      await bloc.close();
      bloc = build(store);
      seen = [];
      subscription = bloc.stream.listen(seen.add);

      await channel(up: true);
      repository.currentResult = activatedRemoteSession;
      await sync();
      expect(bloc.state, isA<RemoteSessionEndedLocally>());
      expect(
        (bloc.state as RemoteSessionEndedLocally).reason,
        RemoteSessionLocalEndReason.notResumable,
      );

      final before = repository.currentCount;
      repository.currentResult = http503;
      await activationAnnounced();
      expect(repository.currentCount, before, reason: 'ignored, no read');
      await expectNoReadsFor(s(140));
      expect(seen.whereType<RemoteSessionLive>(), isEmpty);
    });

    test('a start whose store could not be read: the session the re-read '
        'finds is refused, not resumed', () async {
      final store = FakeEndedRemoteSessionStore()..failingReads = true;
      await subscription.cancel();
      await bloc.close();
      bloc = build(store);
      seen = [];
      subscription = bloc.stream.listen(seen.add);

      await channel(up: true);
      repository.currentResult = http503;
      await creationAnnounced();
      repository.currentResult = activatedRemoteSession;
      await elapse(s(2));
      expect(bloc.state, isA<RemoteSessionEndedLocally>());
      expect(seen.whereType<RemoteSessionLive>(), isEmpty);
      await expectNoReadsFor(s(140));
    });
  });
}
