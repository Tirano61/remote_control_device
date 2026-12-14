import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/diagnostics/domain/diagnostics_reporter.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/usecases/publish_device_diagnostics.dart';

import '../../../fakes/diagnostics_fakes.dart';
import '../../../fakes/manual_timers.dart';

Duration s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

BatteryReading discharging(int level) =>
    BatteryReading(level: level, status: BatteryChargeStatus.discharging);
BatteryReading charging(int level) =>
    BatteryReading(level: level, status: BatteryChargeStatus.charging);

/// Prompt 48: when the tablet publishes its diagnostics. Every deadline runs
/// on a [ManualTimers]; the repository is scripted.
void main() {
  late ManualTimers timers;
  late FakeDeviceDiagnosticsRepository repository;
  late FakeAppBuildSource appBuild;
  late FakeBatteryMonitor battery;
  late List<String> logs;
  late DiagnosticsReporter reporter;

  DiagnosticsReporter build() => DiagnosticsReporter(
    publish: PublishDeviceDiagnostics(
      appBuild: appBuild,
      repository: repository,
    ),
    batteryMonitor: battery,
    timerFactory: timers.factory,
    clock: () => timers.now,
    log: logs.add,
  );

  setUp(() {
    timers = ManualTimers();
    repository = FakeDeviceDiagnosticsRepository();
    appBuild = FakeAppBuildSource();
    battery = FakeBatteryMonitor(discharging(78));
    logs = [];
    reporter = build();
  });

  tearDown(() async {
    await reporter.close();
    await battery.close();
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> elapse(Duration duration) async {
    timers.elapse(duration);
    await settle();
  }

  /// Like [elapse], a minute at a time, so a publication that lands can set
  /// the next deadline before the clock passes it.
  Future<void> elapseStepwise(Duration duration) async {
    var left = duration;
    while (left > Duration.zero) {
      final step = left < s(60) ? left : s(60);
      await elapse(step);
      left -= step;
    }
  }

  Future<void> started() async {
    reporter.start();
    await settle();
  }

  /// Started, and the first publication made at 5 s.
  Future<void> firstPublished() async {
    await started();
    await elapse(s(5));
    expect(repository.published, hasLength(1));
  }

  DeviceDiagnostics expected(BatteryReading reading) =>
      DeviceDiagnostics.fromReadings(app: testAppBuild, battery: reading);

  group('15. the first publication', () {
    test('after the settle delay, once, with everything known', () async {
      await started();
      await elapse(s(4.9));
      expect(repository.published, isEmpty);

      await elapse(s(0.1));
      expect(repository.published, [expected(discharging(78))]);

      await elapse(const Duration(hours: 3));
      expect(repository.published, hasLength(1), reason: 'no timer of its own');
    });

    test('readings arriving before it leave are grouped: only the latest',
        () async {
      await started();
      await battery.report(discharging(77));
      await battery.report(charging(77));
      await battery.report(charging(78));
      await elapse(s(5));

      expect(repository.published, [expected(charging(78))]);
    });

    test('45. no battery channel: published with the version alone', () async {
      battery.replayOnListen = false;
      await started();
      await elapse(s(5));

      expect(repository.published.single.appVersion, '1.4.0');
      expect(repository.published.single.batteryLevel, isNull);
      expect(repository.published.single.isCharging, isNull);
    });

    test('nothing known: nothing sent, until something is', () async {
      battery.replayOnListen = false;
      appBuild.info = AppBuildInfo.unknown;
      await started();
      await elapse(s(5));
      expect(repository.published, isEmpty);

      await battery.report(discharging(40));
      await elapse(s(60));
      expect(repository.published, [
        DeviceDiagnostics.fromReadings(battery: discharging(40)),
      ]);
    });
  });

  group('10, 27. relevant changes', () {
    test('a level step under 5 points is not published; 5 points is',
        () async {
      await firstPublished();
      for (final level in [77, 76, 75, 74]) {
        await battery.report(discharging(level));
        await elapse(s(120));
      }
      expect(repository.published, hasLength(1));

      await battery.report(discharging(73));
      await elapse(s(5));
      expect(repository.published.last, expected(discharging(73)));
    });

    test('the step counts from the last published level, both ways', () async {
      await firstPublished();
      await battery.report(charging(78));
      await elapse(s(60));
      expect(repository.published, hasLength(2));
      await battery.report(charging(82));
      await elapse(s(120));
      expect(repository.published, hasLength(2));
      await battery.report(charging(83));
      await elapse(s(60));
      expect(repository.published.last.batteryLevel, 83);
    });

    test('8-10. plugged in, full, unplugged: each is a publication', () async {
      battery = FakeBatteryMonitor(discharging(96));
      reporter = build();
      await firstPublished();

      await battery.report(charging(96));
      await elapse(s(60));
      expect(repository.published.last.isCharging, isTrue);

      await battery.report(
        const BatteryReading(level: 100, status: BatteryChargeStatus.full),
      );
      await elapse(s(60));
      expect(repository.published.last.isCharging, isFalse);
      expect(repository.published.last.batteryLevel, 100);

      await battery.report(discharging(100));
      await elapse(s(120));
      expect(repository.published, hasLength(3),
          reason: 'full and discharging are both "not charging"');
    });

    test('11. an unknown charging state is not a change', () async {
      await firstPublished();
      await battery.report(const BatteryReading(level: 78));
      await elapse(s(120));
      expect(repository.published, hasLength(1));
    });

    test('a change that reverts before it leaves is not published', () async {
      await firstPublished();
      await elapse(s(60));
      await battery.report(charging(78));
      await elapse(s(2));
      await battery.report(discharging(78));
      await elapse(s(10));
      expect(repository.published, hasLength(1));
      expect(logs.last, contains('nothing changed'));
    });
  });

  group('11, 28. frequency', () {
    test('one publication a minute at most, whatever the reasons', () async {
      await firstPublished();
      final publishedAt = [timers.now];
      // Ten minutes of a charger that flaps every 5 s, with logins and
      // reconnections thrown in.
      for (var second = 1; second <= 600; second++) {
        if (second % 5 == 0) {
          await battery.report(
            second % 10 == 0 ? charging(78) : discharging(78),
          );
        }
        if (second % 35 == 0) reporter.onLogin();
        if (second % 25 == 0) reporter.onBackendReachable();
        final before = repository.published.length;
        await elapse(s(1));
        if (repository.published.length > before) publishedAt.add(timers.now);
      }

      expect(publishedAt.length, lessThanOrEqualTo(11));
      expect(publishedAt.length, greaterThan(5),
          reason: 'the changes are still published, a minute apart');
      for (var i = 1; i < publishedAt.length; i++) {
        expect(
          publishedAt[i] - publishedAt[i - 1],
          greaterThanOrEqualTo(s(60)),
        );
      }
      expect(repository.maxInFlight, 1);
    });

    test('a change right after a publication waits out the minute', () async {
      await firstPublished();
      await battery.report(charging(78));
      await elapse(s(59.9));
      expect(repository.published, hasLength(1));
      await elapse(s(0.1));
      expect(repository.published, hasLength(2));
    });
  });

  group('21. 429', () {
    test('the wait the backend asks for, when longer than the minute',
        () async {
      repository.answers.add(const DiagnosticsRateLimited(Duration(seconds: 150)));
      await started();
      await elapse(s(5));
      expect(repository.published, hasLength(1));

      // A relevant change while waiting does not bring it forward.
      await battery.report(charging(78));
      await elapse(s(149.9));
      expect(repository.published, hasLength(1));
      await elapse(s(0.1));
      expect(repository.published, hasLength(2));
      expect(repository.published.last, expected(charging(78)),
          reason: 'the latest reading, not the refused one');
    });

    test('a short wait still respects the minute', () async {
      repository.answers.add(const DiagnosticsRateLimited(Duration(seconds: 6)));
      await started();
      await elapse(s(5));
      await elapse(s(59.9));
      expect(repository.published, hasLength(1));
      await elapse(s(0.1));
      expect(repository.published, hasLength(2));
    });

    test('an absurd wait is capped at 10 minutes', () async {
      repository.answers.add(const DiagnosticsRateLimited(Duration(days: 2)));
      await started();
      await elapse(s(5));
      await elapse(const Duration(minutes: 10));
      expect(repository.published, hasLength(2));
    });
  });

  group('13, 22-25, 29. transient failures', () {
    for (final (name, failure) in [
      ('network (Wi-Fi gone)', const NetworkFailure()),
      ('timeout', const NetworkFailure(debugDetail: 'receiveTimeout')),
      ('500', const ServerFailure(statusCode: 500)),
      ('503', const ServerFailure(statusCode: 503)),
      ('a 429 without the code', const ServerFailure(statusCode: 429)),
      ('an unreadable answer', const ServerFailure()),
      ('a renewal that could not reach the backend', const NetworkFailure()),
    ]) {
      test('$name: retried on the backoff, then waits for a reason', () async {
        repository.answers.addAll(List.filled(6, DiagnosticsFailed(failure)));
        await started();
        await elapse(s(5));
        final attempts = <Duration>[timers.now];
        for (final step in [60, 120, 300, 600, 1200]) {
          await elapse(s(step - 0.1));
          expect(repository.published, hasLength(attempts.length));
          await elapse(s(0.1));
          attempts.add(timers.now);
          expect(repository.published, hasLength(attempts.length));
        }
        // Six attempts, about 38 minutes: no more on its own.
        await elapse(const Duration(hours: 6));
        expect(repository.published, hasLength(6));
        expect(timers.pending, isEmpty);
      });
    }

    test('25-26. Wi-Fi back: the socket reconnects and the publication goes '
        'at once, the latest reading', () async {
      repository.answers.add(const DiagnosticsFailed(NetworkFailure()));
      await started();
      await elapse(s(5));
      await battery.report(discharging(70));
      await elapse(s(30));
      expect(repository.published, hasLength(1));

      reporter.onBackendReachable();
      // Repeated network events change nothing.
      reporter
        ..onBackendReachable()
        ..onBackendReachable();
      await elapse(s(29.9));
      expect(repository.published, hasLength(1), reason: 'still the minute');
      await elapse(s(0.1));
      expect(repository.published, [
        expected(discharging(78)),
        expected(discharging(70)),
      ]);
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(2));
    });

    test('retries exhausted: the battery does not wake it, a reconnection does',
        () async {
      repository.answers.addAll(
        List.filled(6, const DiagnosticsFailed(NetworkFailure())),
      );
      await started();
      await elapseStepwise(const Duration(hours: 1));
      expect(repository.published, hasLength(6));

      await battery.report(charging(50));
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(6));

      reporter.onBackendReachable();
      await elapse(s(5));
      expect(repository.published, hasLength(7));
      expect(repository.published.last, expected(charging(50)));
    });

    test('the backend reachable with nothing owed publishes nothing', () async {
      await firstPublished();
      reporter.onBackendReachable();
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(1));
    });
  });

  group('12, 20. authorisation', () {
    test('16. not sent (no Device JWT): no retry until a login', () async {
      repository.answers.add(const DiagnosticsNotSent());
      await started();
      await elapse(s(5));
      await battery.report(charging(78));
      reporter.onBackendReachable();
      await elapse(const Duration(hours: 2));
      expect(repository.published, hasLength(1));

      reporter.onLogin();
      await elapse(s(5));
      expect(repository.published, hasLength(2));
    });

    test('20. 401 after the renewal: no login loop, no retries', () async {
      repository.answers.add(const DiagnosticsFailed(AuthFailure()));
      await started();
      await elapse(s(5));
      await battery.report(charging(10));
      reporter.onBackendReachable();
      await elapse(const Duration(hours: 2));
      expect(repository.published, hasLength(1));
      expect(timers.pending, isEmpty);
    });

    test('I. credential rejected: nothing more, even after a reconnection',
        () async {
      repository.answers.add(
        const DiagnosticsFailed(CredentialRejectedFailure()),
      );
      await started();
      await elapse(s(5));
      reporter.onBackendReachable();
      await battery.report(charging(10));
      await elapse(const Duration(hours: 2));
      expect(repository.published, hasLength(1));
    });

    test('H. a renewal (a new Device JWT) is a reason to publish', () async {
      await firstPublished();
      await elapse(s(600));
      reporter.onLogin();
      await elapse(s(5));
      expect(repository.published, hasLength(2));
    });

    test('a login while a publication is on the wire adds nothing', () async {
      repository.hold = true;
      await started();
      await elapse(s(5));
      reporter.onLogin();
      repository.release();
      await settle();
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(1));
    });
  });

  group('19. refused', () {
    test('400: that reading is not repeated; the next change is published',
        () async {
      repository.answers.add(const DiagnosticsFailed(ValidationFailure()));
      await started();
      await elapse(s(5));
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(1));

      await battery.report(charging(78));
      await elapse(s(5));
      expect(repository.published, hasLength(2));
    });

    test('404 (no endpoint): nothing more in this session, not even after a '
        'login; the next session tries again', () async {
      repository.answers.add(const DiagnosticsFailed(NotFoundFailure()));
      await started();
      await elapse(s(5));
      reporter
        ..onLogin()
        ..onBackendReachable();
      await battery.report(charging(10));
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(1));

      reporter
        ..stop()
        ..start();
      await settle();
      await elapse(s(5));
      expect(repository.published, hasLength(2));
    });

    test('18. superseded (applied: false) is an answer: not repeated', () async {
      repository.answers.add(
        DiagnosticsPublished(sent: expected(discharging(78)), applied: false),
      );
      await started();
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(1));
    });
  });

  group('16, 30-35. concurrency and generations', () {
    test('30. never two publications on the wire', () async {
      repository.hold = true;
      await started();
      await elapse(s(5));
      expect(reporter.isPublishing, isTrue);

      reporter
        ..onLogin()
        ..onBackendReachable();
      await battery.report(charging(10));
      await elapse(s(600));
      expect(repository.published, hasLength(1));
      expect(repository.maxInFlight, 1);

      // It lands: what changed meanwhile goes next, once.
      repository.release();
      await settle();
      await elapse(s(5));
      expect(repository.published, hasLength(2));
      expect(repository.published.last, expected(charging(10)));
      repository.release();
      await settle();
      expect(repository.maxInFlight, 1);
    });

    test('31. a late answer for an ended session changes nothing in the new '
        'one', () async {
      repository.hold = true;
      await started();
      await elapse(s(5));

      // Re-enrollment, or a refusal and a new login: a new generation while
      // the old publication is still on the wire.
      reporter
        ..stop()
        ..start();
      await settle();
      await elapse(s(5));
      expect(repository.published, hasLength(1), reason: 'one on the wire');

      // The old one fails late: no backoff, no halt for the new generation.
      repository.release(const DiagnosticsFailed(AuthFailure()));
      await settle();
      await elapse(s(55));
      expect(repository.published, hasLength(2),
          reason: 'the new generation publishes its own, a minute after');
      repository.release();
      await settle();
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(2));
    });

    test('a late success for an ended session does not settle the new one',
        () async {
      repository.hold = true;
      await started();
      await elapse(s(5));
      reporter
        ..stop()
        ..start();
      await settle();

      repository.release();
      await settle();
      await elapse(s(60));
      expect(repository.published, hasLength(2));
    });

    test('33. stopped: no publication, no timer, battery not watched', () async {
      await started();
      expect(battery.isWatching, isTrue);
      reporter.stop();
      await settle();

      expect(battery.isWatching, isFalse);
      expect(timers.pending, isEmpty);
      reporter
        ..onLogin()
        ..onBackendReachable();
      await elapse(const Duration(hours: 1));
      expect(repository.published, isEmpty);
    });

    test('34. a new session (re-enrollment) publishes again, even unchanged',
        () async {
      await firstPublished();
      reporter.stop();
      await elapse(s(120));
      reporter.start();
      await settle();
      await elapse(s(5));
      expect(repository.published, hasLength(2));
      expect(repository.published.last, repository.published.first);
    });

    test('35. a restarted process publishes at once: nothing survives it',
        () async {
      await firstPublished();
      await reporter.close();

      reporter = build();
      await started();
      await elapse(s(5));
      expect(repository.published, hasLength(2));
    });

    test('40. one battery listener per session, released every time',
        () async {
      reporter.start();
      reporter.start();
      await settle();
      expect(battery.listenCount, 2);
      expect(battery.cancelCount, 1);
      expect(battery.isWatching, isTrue);

      reporter.stop();
      reporter.stop();
      await settle();
      expect(battery.cancelCount, 2);

      reporter.start();
      await settle();
      await reporter.close();
      await settle();
      expect(battery.isWatching, isFalse);
    });

    test('closed: a late answer and late events do nothing', () async {
      repository.hold = true;
      await started();
      await elapse(s(5));
      await reporter.close();
      repository.release(const DiagnosticsFailed(NetworkFailure()));
      await settle();
      reporter
        ..start()
        ..onLogin()
        ..onBackendReachable();
      await elapse(const Duration(hours: 1));
      expect(repository.published, hasLength(1));
      expect(timers.pending, isEmpty);
    });
  });

  test('44. what it logs is readings and outcomes, nothing else', () async {
    repository.answers.addAll([
      const DiagnosticsFailed(NetworkFailure()),
      const DiagnosticsRateLimited(Duration(seconds: 90)),
      const DiagnosticsFailed(AuthFailure()),
    ]);
    await started();
    await elapseStepwise(const Duration(minutes: 10));
    reporter.onLogin();
    await elapseStepwise(const Duration(minutes: 10));

    expect(logs, isNotEmpty);
    for (final line in logs) {
      expect(line, isNot(contains('Bearer')));
      expect(line, isNot(contains('token')));
      expect(line, isNot(contains('secret')));
      expect(line, isNot(contains('deviceId')));
    }
  });
}
