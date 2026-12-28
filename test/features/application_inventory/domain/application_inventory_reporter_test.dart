import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/application_inventory/domain/application_inventory_reporter.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';

import '../../../fakes/application_inventory_fakes.dart';
import '../../../fakes/manual_timers.dart';

Duration s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

void main() {
  late ManualTimers timers;
  late FakeInstalledApplications tablet;
  late FakeDeviceApplicationsRepository repository;
  late List<String> warnings;
  late ApplicationInventoryReporter reporter;

  setUp(() {
    timers = ManualTimers();
    tablet = FakeInstalledApplications();
    repository = FakeDeviceApplicationsRepository();
    warnings = [];
    reporter = ApplicationInventoryReporter(
      applications: tablet,
      repository: repository,
      timerFactory: timers.factory,
      clock: () => timers.now,
      warn: warnings.add,
    );
  });

  tearDown(() async {
    await reporter.close();
    await tablet.close();
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// In steps of 5 s, so an answer can set the next deadline before the clock
  /// passes it.
  Future<void> elapse(Duration duration) async {
    await settle();
    var left = duration;
    while (left > Duration.zero) {
      final step = left < s(5) ? left : s(5);
      timers.elapse(step);
      await settle();
      left -= step;
    }
  }

  ApplicationInventory inventory(List<ApplicationCheck> checks) =>
      ApplicationInventory.fromChecks(checks)!;

  Future<void> firstStored() async {
    reporter.start();
    await elapse(s(5));
    expect(repository.sent, [inventory(tabletChecks())]);
  }

  final updated = tabletChecks(jaguar('3.5.0', '19'));
  final removed = tabletChecks(const ApplicationNotDetected(jaguarId));

  group('when', () {
    test('READY: once after the settle delay, and no timer of its own',
        () async {
      reporter.start();
      await elapse(s(4));
      expect(tablet.checkCount, 0);
      await elapse(s(1));
      expect(repository.sent, [inventory(tabletChecks())]);
      await elapse(const Duration(hours: 2));
      expect(repository.sent, hasLength(1));
      expect(tablet.checkCount, 1);
    });

    test('installed, updated, removed while running: each is sent', () async {
      tablet.checks = removed;
      reporter.start();
      await elapse(s(60));
      for (final checks in [tabletChecks(), updated, removed]) {
        await tablet.change(checks);
        await elapse(s(60));
        expect(repository.sent.last, inventory(checks));
      }
      expect(repository.sent, hasLength(4));
    });

    test('several changes together are one inventory, with the last state',
        () async {
      await firstStored();
      await elapse(s(60));
      await tablet.change(updated);
      await elapse(s(2));
      await tablet.change(removed);
      await elapse(s(60));
      expect(repository.sent, hasLength(2));
      expect(repository.sent.last, inventory(removed));
    });

    test('opened again or reconnected with nothing new: checked, not sent',
        () async {
      await firstStored();
      reporter.onAppResumed();
      await elapse(s(60));
      reporter.onBackendReachable();
      await elapse(s(60));
      expect(tablet.checkCount, 3);
      expect(repository.sent, hasLength(1));
    });

    test('a change nobody announced is found when the app is opened again, or '
        'when the socket is back', () async {
      await firstStored();
      tablet.checks = updated;
      reporter.onAppResumed();
      await elapse(s(60));
      expect(repository.sent.last, inventory(updated));

      tablet.checks = removed;
      reporter.onBackendReachable();
      await elapse(s(60));
      expect(repository.sent.last, inventory(removed));
    });

    test('a login sends even with nothing new, as the contract asks', () async {
      await firstStored();
      reporter.onLogin();
      await elapse(s(60));
      expect(repository.sent, hasLength(2));
    });

    test('never two within a minute, however many reasons', () async {
      await firstStored();
      for (var i = 0; i < 10; i++) {
        await tablet.change(tabletChecks(jaguar('3.4.$i', '2$i')));
        reporter.onAppResumed();
        await elapse(s(5));
      }
      expect(repository.sent, hasLength(1));
      await elapse(s(10));
      expect(repository.sent, hasLength(2));
      expect(repository.sent.last, inventory(tabletChecks(jaguar('3.4.9', '29'))));
    });

    test('not READY: nothing is watched, checked or sent', () async {
      await tablet.change(updated);
      reporter
        ..onAppResumed()
        ..onLogin()
        ..onBackendReachable();
      await elapse(s(120));
      expect(tablet.checkCount, 0);

      reporter.start();
      expect(tablet.isWatching, isTrue);
      reporter.stop();
      await settle();
      expect(tablet.isWatching, isFalse);
      await elapse(s(120));
      expect(repository.sent, isEmpty);
    });
  });

  group('a query that fails', () {
    test('sends nothing, and is retried until it can be trusted', () async {
      await firstStored();
      await tablet.change([
        ...removed,
        const ApplicationCheckFailed('com.dramirez.st7mixer'),
      ]);
      await elapse(s(60));
      expect(repository.sent, hasLength(1), reason: 'the backend keeps it');

      tablet.checks = removed;
      await elapse(s(60));
      expect(repository.sent, hasLength(2));
      expect(repository.sent.last, inventory(removed));
    });

    test('runs out of retries and starts again with a new reason', () async {
      tablet.checks = const [];
      reporter.start();
      await elapse(const Duration(hours: 2));
      expect(tablet.checkCount, 6, reason: 'one and five retries');
      expect(repository.sent, isEmpty);

      await tablet.change(tabletChecks());
      await elapse(s(5));
      expect(repository.sent, hasLength(1));
    });
  });

  group('one at a time', () {
    test('a change while one is on the wire waits, and is sent after it',
        () async {
      repository.hold = true;
      await firstStored();
      await tablet.change(updated);
      await elapse(s(300));
      expect(repository.sent, hasLength(1));

      repository.release();
      await settle();
      await elapse(s(5));
      expect(repository.sent, hasLength(2));
      expect(repository.sent.last, inventory(updated));
      expect(repository.maxInFlight, 1);
    });

    test('changed and changed back while on the wire: nothing more to send',
        () async {
      repository.hold = true;
      await firstStored();
      await tablet.change(updated);
      await tablet.change(tabletChecks());
      repository.release();
      await elapse(s(120));
      expect(repository.sent, hasLength(1));
      expect(tablet.checkCount, 2);
    });

    test('a change while the packages are being read is read again', () async {
      tablet.gate = Completer<void>();
      reporter.start();
      await elapse(s(5));
      await tablet.change(updated);
      tablet.gate!.complete();
      await elapse(s(60));
      expect(repository.sent, [
        inventory(tabletChecks()),
        inventory(updated),
      ]);
    });

    test('a change during an attempt that fails goes with the retry', () async {
      repository.hold = true;
      await firstStored();
      await tablet.change(updated);
      repository
        ..release(const InventoryFailed(NetworkFailure()))
        ..hold = false;
      await elapse(s(60));
      expect(repository.sent, [inventory(tabletChecks()), inventory(updated)]);
    });

    test('a change during the last retry is not lost', () async {
      repository.answers.addAll(
        List.filled(5, const InventoryFailed(NetworkFailure())),
      );
      reporter.start();
      await elapse(const Duration(minutes: 19));
      expect(repository.sent, hasLength(5));
      repository.hold = true;
      await elapse(const Duration(minutes: 20));
      expect(repository.sent, hasLength(6), reason: 'the last one');
      await tablet.change(updated);
      repository
        ..release(const InventoryFailed(NetworkFailure()))
        ..hold = false;
      await elapse(s(60));
      expect(repository.sent.last, inventory(updated));
    });

    test('a session that ends while the packages are read sends nothing',
        () async {
      tablet.gate = Completer<void>();
      reporter.start();
      await elapse(s(5));
      reporter.stop();
      tablet.gate!.complete();
      await elapse(s(120));
      expect(repository.sent, isEmpty);
    });

    test('a new session waits for the old answer, and is not touched by it',
        () async {
      repository.hold = true;
      await firstStored();
      reporter
        ..stop()
        ..start();
      await elapse(s(90));
      expect(repository.sent, hasLength(1));
      repository
        ..release(const InventoryPackagesUnknown([jaguarId]))
        ..hold = false;
      await elapse(s(5));
      expect(repository.sent, hasLength(2));
      expect(warnings, isEmpty);
      expect(repository.maxInFlight, 1);
    });
  });

  group('answers', () {
    test('superseded: not retried, but the next reason sends again', () async {
      repository.answers.add(const InventoryProcessed(applied: false));
      await firstStored();
      await elapse(const Duration(hours: 1));
      expect(repository.sent, hasLength(1));

      reporter.onAppResumed();
      await elapse(s(5));
      expect(repository.sent, hasLength(2));
    });

    test('a lost request may have been stored: sent again even if the tablet '
        'is back to what was accepted before', () async {
      await firstStored();
      await elapse(s(60));
      repository.answers.add(const InventoryFailed(NetworkFailure()));
      await tablet.change(updated);
      await elapse(s(5));
      expect(repository.sent, hasLength(2));

      await tablet.change(tabletChecks());
      await elapse(s(60));
      expect(repository.sent, hasLength(3));
      expect(repository.sent.last, inventory(tabletChecks()));
    });

    test('offline: five retries, then the socket back sends the latest',
        () async {
      repository.answers.addAll(
        List.filled(6, const InventoryFailed(NetworkFailure())),
      );
      reporter.start();
      await elapse(const Duration(hours: 3));
      expect(repository.sent, hasLength(6));

      tablet.checks = updated;
      reporter.onBackendReachable();
      await elapse(s(5));
      expect(repository.sent, hasLength(7));
      expect(repository.sent.last, inventory(updated));
    });

    test('the socket back does not wait for the backoff', () async {
      repository.answers.addAll(
        List.filled(3, const InventoryFailed(ServerFailure(statusCode: 503))),
      );
      reporter.start();
      await elapse(s(5 + 60 + 120));
      expect(repository.sent, hasLength(3), reason: 'next one in 5 minutes');
      reporter.onBackendReachable();
      await elapse(s(60));
      expect(repository.sent, hasLength(4));
    });

    test('429: the wait it asks for, then the latest state', () async {
      repository.answers.add(const InventoryRateLimited(Duration(minutes: 3)));
      await firstStored();
      await tablet.change(updated);
      reporter.onBackendReachable();
      await elapse(s(179));
      expect(repository.sent, hasLength(1));
      await elapse(s(1));
      expect(repository.sent, hasLength(2));
      expect(repository.sent.last, inventory(updated));
    });

    test('429 right after a network failure is still followed up', () async {
      repository.answers.addAll(const [
        InventoryFailed(NetworkFailure()),
        InventoryRateLimited(Duration(seconds: 6)),
      ]);
      reporter.start();
      await elapse(s(5 + 60 + 60));
      expect(repository.sent, hasLength(3));
    });

    test('429 asking for a day is bounded', () async {
      repository.answers.add(const InventoryRateLimited(Duration(days: 1)));
      await firstStored();
      await elapse(const Duration(minutes: 10));
      expect(repository.sent, hasLength(2));
    });

    test('unknown packages: said once, nothing resent whatever happens, and '
        'one try per login so an updated catalog is noticed', () async {
      repository.answers.add(const InventoryPackagesUnknown([yaguarId]));
      await firstStored();
      expect(warnings.single, contains(yaguarId));

      await tablet.change(updated);
      reporter
        ..onAppResumed()
        ..onBackendReachable();
      await elapse(const Duration(hours: 3));
      expect(repository.sent, hasLength(1));

      reporter.onLogin();
      await elapse(s(5));
      expect(repository.sent, hasLength(2));
      await elapse(s(60));
      await tablet.change(removed);
      await elapse(s(5));
      expect(repository.sent, hasLength(3), reason: 'back to normal');
    });

    test('401, 400, 404 or not sent: nothing until the next login', () async {
      for (final outcome in const [
        InventoryFailed(AuthFailure()),
        InventoryFailed(CredentialRejectedFailure()),
        InventoryFailed(ValidationFailure()),
        InventoryFailed(NotFoundFailure()),
        InventoryNotSent(),
      ]) {
        final before = repository.sent.length;
        repository.answers.add(outcome);
        reporter.onLogin();
        if (before == 0) reporter.start();
        await elapse(s(60));
        expect(repository.sent, hasLength(before + 1), reason: '$outcome');
        await tablet.change(before.isEven ? updated : removed);
        await elapse(const Duration(hours: 1));
        expect(repository.sent, hasLength(before + 1), reason: '$outcome');
      }
    });

    test('a login caused by the request itself does not send it twice',
        () async {
      repository.hold = true;
      await firstStored();
      reporter.onLogin();
      repository.release();
      await elapse(const Duration(hours: 1));
      expect(repository.sent, hasLength(1));
    });
  });

  test('closed: nothing more, whatever lands', () async {
    repository.hold = true;
    await firstStored();
    await reporter.close();
    repository.release(const InventoryFailed(NetworkFailure()));
    reporter
      ..start()
      ..onAppResumed();
    await elapse(const Duration(hours: 1));
    expect(repository.sent, hasLength(1));
    expect(timers.pending, isEmpty);
  });
}
