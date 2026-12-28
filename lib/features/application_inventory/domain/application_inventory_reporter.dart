import 'dart:async';

import 'package:remote_control_device/core/async/monotonic_clock.dart';
import 'package:remote_control_device/core/async/timer_factory.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';
import 'package:remote_control_device/features/application_inventory/domain/repositories/device_applications_repository.dart';
import 'package:remote_control_device/features/application_inventory/domain/services/installed_applications.dart';

/// Where the reporter says what it decided. Never handed a credential.
typedef InventoryLog = void Function(String message);

void _silent(String message) {}

/// The numbers of the reporting policy.
class InventoryReportingPolicy {
  const InventoryReportingPolicy({
    this.settleDelay = const Duration(seconds: 5),
    this.minimumInterval = const Duration(seconds: 60),
    this.retryBackoff = const [
      Duration(minutes: 1),
      Duration(minutes: 2),
      Duration(minutes: 5),
      Duration(minutes: 10),
      Duration(minutes: 20),
    ],
    this.longestRateLimitWait = const Duration(minutes: 10),
  });

  /// How long a reason waits before anything is checked: several applications
  /// changing together become one inventory, and after a reconnection the
  /// remote session's own REST reads go first.
  final Duration settleDelay;

  /// The least time between two inventories sent by this process, against the
  /// backend's 10 at once and one every 6 s.
  final Duration minimumInterval;

  /// Waits after consecutive failures, of the query or of the request. Once
  /// they run out only a new reason starts it again.
  final List<Duration> retryBackoff;

  /// The longest wait a `429` is allowed to impose.
  final Duration longestRateLimitWait;
}

/// Decides when the tablet checks its Balanzas Hook applications and when it
/// reports them.
///
/// It runs only between [start] and [stop], while the device session is READY;
/// each such stretch is one *generation*:
///
/// ```text
/// start(), onLogin()      check, and send whatever the result (the contract
///                         asks for one after every login)
/// a package changed,      check, and send only if it differs from what the
/// the app opened again,   backend last accepted, or if it is not known what
/// the socket is back      the backend has
/// stop()                  nothing more; a late answer changes nothing
/// ```
///
/// Always one at a time: the packages are read immediately before sending, and
/// a change that arrives while an inventory is on the wire is checked again
/// once it lands. The backend orders inventories by the moment it receives
/// them, so two at once could end with the older one stored.
///
/// ```text
/// a query failed         nothing is sent (the backend keeps the last one);
///                        retried on the backoff
/// 200 applied            done until something changes
/// 200 superseded         done, not retried; what is stored is not known to be
///                        this one, so the next reason sends again
/// 429                    the backend's wait, then checked again
/// network, timeout, 5xx  retried on the backoff, and sent even if it matches
///                        the last accepted one: the lost request may have
///                        been stored
/// unknown packages, 400, nothing until the next login or start: the same
/// 401, 404, other 4xx    inventory would end the same way
/// ```
///
/// Informative only. Nothing here touches the remote session, the screen or
/// the accessibility service, and none of them waits for it.
class ApplicationInventoryReporter {
  ApplicationInventoryReporter({
    required InstalledApplications applications,
    required DeviceApplicationsRepository repository,
    InventoryReportingPolicy policy = const InventoryReportingPolicy(),
    TimerFactory timerFactory = systemTimerFactory,
    MonotonicClock clock = systemMonotonicClock,
    InventoryLog log = _silent,
    InventoryLog warn = _silent,
  }) : _applications = applications,
       _repository = repository,
       _policy = policy,
       _timerFactory = timerFactory,
       _clock = clock,
       _log = log,
       _warn = warn;

  final InstalledApplications _applications;
  final DeviceApplicationsRepository _repository;
  final InventoryReportingPolicy _policy;
  final TimerFactory _timerFactory;
  final MonotonicClock _clock;
  final InventoryLog _log;

  /// For what somebody has to fix outside this tablet.
  final InventoryLog _warn;

  // One generation: between start() and stop().

  /// Moves on every [start], [stop] and [close].
  int _generation = 0;
  bool _active = false;
  StreamSubscription<void>? _changes;

  /// Something may have changed since the packages were last read.
  bool _checkOwed = false;

  /// Send whatever the check says: a login, or a request whose fate is
  /// unknown.
  bool _sendOwed = false;

  /// What the backend last stored, as far as this generation knows.
  ApplicationInventory? _accepted;

  /// Consecutive failures, of the query or of the request.
  int _failures = 0;

  /// A reason arrived while an attempt was under way: if that attempt fails,
  /// the backoff starts over instead of running out on it.
  bool _reasonWhileBusy = false;

  /// The backend refused in a way that repeating would not change.
  bool _halted = false;

  // The process: every generation shares these.

  bool _busy = false;
  Duration? _lastSentAt;
  Duration? _notBefore;
  Timer? _timer;
  Duration? _timerDueAt;
  bool _closed = false;

  /// The device session became READY.
  void start() {
    if (_closed) return;
    _endGeneration();
    _active = true;
    _checkOwed = true;
    _sendOwed = true;
    _accepted = null;
    _failures = 0;
    _halted = false;
    _changes = _applications.changes.listen(
      (_) => _onReason(),
      onError: (Object _) {},
    );
    _schedule(_policy.settleDelay);
  }

  /// The device session is no longer READY.
  void stop() {
    if (_active) _endGeneration();
  }

  /// A new Device JWT was installed. It also lifts a halt: this is how a
  /// backend whose catalog was updated meanwhile gets the inventory, at the
  /// cost of one request per login.
  void onLogin() {
    if (!_active) return;
    // The inventory being sent is the one whose 401 caused this login, or one
    // that reaches the backend right after it.
    if (_busy) return;
    _halted = false;
    _checkOwed = true;
    _sendOwed = true;
    _restartRetries();
    _schedule(_policy.settleDelay);
  }

  /// The backend accepted the socket again: whatever failed is tried now, and
  /// changes missed meanwhile are noticed.
  void onBackendReachable() {
    if (!_active || _halted) return;
    _checkOwed = true;
    if (_busy) {
      _reasonWhileBusy = true;
      return;
    }
    _restartRetries();
    _schedule(_policy.settleDelay);
  }

  /// The application is in the foreground again. Changes made while the
  /// process was frozen may never have been announced.
  void onAppResumed() => _onReason();

  /// Ends everything for good.
  Future<void> close() async {
    if (_closed) return;
    _endGeneration();
    _closed = true;
  }

  void _onReason() {
    if (!_active || _halted) return;
    _checkOwed = true;
    if (_busy) {
      _reasonWhileBusy = true;
      return;
    }
    // A check already set reads the latest state anyway, and a wait after a
    // failure is not shortened.
    if (_timer != null) return;
    _schedule(_policy.settleDelay);
  }

  void _restartRetries() {
    if (_failures == 0) return;
    _failures = 0;
    _cancelTimer();
  }

  /// Sets the one timer to [delay] from now, or later if the minimum interval
  /// or a `429` say so — unless it is already set to go earlier.
  void _schedule(Duration delay) {
    if (!_active || _closed) return;
    final now = _clock();
    var due = now + delay;
    final lastSent = _lastSentAt;
    if (lastSent != null && due < lastSent + _policy.minimumInterval) {
      due = lastSent + _policy.minimumInterval;
    }
    final notBefore = _notBefore;
    if (notBefore != null && due < notBefore) due = notBefore;
    final pending = _timerDueAt;
    if (_timer != null && pending != null && pending <= due) return;
    _cancelTimer();
    _timerDueAt = due;
    _timer = _timerFactory(due - now, _onTimer);
  }

  void _onTimer() {
    _timer = null;
    _timerDueAt = null;
    unawaited(_run());
  }

  Future<void> _run() async {
    if (!_active || _halted || _busy) return;
    final generation = _generation;
    _busy = true;
    try {
      await _checkAndSend(generation);
    } finally {
      _busy = false;
      if (generation == _generation) {
        // A change that arrived while this one was read or sent. After a
        // failure the retry is already set, and reads it too.
        if (_checkOwed && !_halted && _failures == 0) {
          _schedule(_policy.settleDelay);
        }
      } else if (_checkOwed) {
        // The current generation's own timer may have fired meanwhile.
        _schedule(Duration.zero);
      }
    }
  }

  Future<void> _checkAndSend(int generation) async {
    _checkOwed = false;
    _reasonWhileBusy = false;
    final inventory = await _read();
    if (generation != _generation) return;

    if (inventory == null) {
      _checkOwed = true;
      _retryLater('the applications could not be checked: nothing sent');
      return;
    }
    if (!_sendOwed && inventory == _accepted) {
      _failures = 0;
      _log('nothing changed since the last inventory');
      return;
    }

    _lastSentAt = _clock();
    final outcome = await _send(inventory);
    if (generation != _generation) {
      _log('answer for an ended session ignored');
      return;
    }
    switch (outcome) {
      case InventoryProcessed(:final applied):
        _failures = 0;
        _sendOwed = false;
        _accepted = applied ? inventory : null;
        _log(
          applied
              ? 'inventory stored: ${inventory.installedCount} installed of '
                    '${inventory.applications.length} checked'
              : 'superseded by an inventory received later: not repeated',
        );
      case InventoryRateLimited(:final retryAfter):
        final wait = _boundRateLimitWait(retryAfter);
        _notBefore = _clock() + wait;
        _failures = 0;
        _checkOwed = true;
        _log('rate limited: next attempt in ${wait.inSeconds} s');
      case InventoryPackagesUnknown(:final packageIds):
        _halted = true;
        _warn(
          'the backend catalog does not have packages this version checks: '
          '${packageIds.join(', ')}. No inventory is stored until the backend '
          'or this application is updated',
        );
      case InventoryNotSent():
        _halted = true;
        _log('not sent: no authorisation; waiting for the next login');
      case InventoryFailed(:final failure):
        if (_isTransient(failure)) {
          _checkOwed = true;
          _sendOwed = true;
          _retryLater('${failure.runtimeType}');
        } else {
          _halted = true;
          _log('${failure.runtimeType}: waiting for the next login');
        }
    }
  }

  // Neither port throws; if one ever did, it is one more failure to retry.

  Future<ApplicationInventory?> _read() async {
    List<ApplicationCheck> checks;
    try {
      checks = await _applications.check();
    } on Object {
      checks = const [];
    }
    return ApplicationInventory.fromChecks(checks);
  }

  Future<InventoryReport> _send(ApplicationInventory inventory) async {
    try {
      return await _repository.report(inventory);
    } on Object catch (error) {
      return InventoryFailed(
        ServerFailure(debugDetail: 'unexpected ${error.runtimeType}'),
      );
    }
  }

  void _retryLater(String reason) {
    final backoff = _policy.retryBackoff;
    if (_reasonWhileBusy) _failures = 0;
    if (_failures >= backoff.length) {
      _log('$reason; retries exhausted, waiting for a new reason');
      return;
    }
    final delay = backoff[_failures++];
    _log('$reason; retry $_failures of ${backoff.length} in '
        '${delay.inSeconds} s');
    _schedule(delay);
  }

  Duration _boundRateLimitWait(Duration wait) {
    if (wait < const Duration(seconds: 1)) return const Duration(seconds: 1);
    if (wait > _policy.longestRateLimitWait) {
      return _policy.longestRateLimitWait;
    }
    return wait;
  }

  void _endGeneration() {
    _generation++;
    _active = false;
    _checkOwed = false;
    _sendOwed = false;
    _cancelTimer();
    final changes = _changes;
    _changes = null;
    unawaited(changes?.cancel());
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _timerDueAt = null;
  }
}

/// Whether trying again later may end differently. A `429` here is one without
/// the backend's code: an intermediary's.
bool _isTransient(Failure failure) => switch (failure) {
  NetworkFailure() || StorageFailure() => true,
  ServerFailure(:final statusCode) =>
    statusCode == null ||
        statusCode >= 500 ||
        statusCode == 408 ||
        statusCode == 429,
  AuthFailure() ||
  CredentialRejectedFailure() ||
  ValidationFailure() ||
  NotFoundFailure() ||
  ConflictFailure() => false,
};
