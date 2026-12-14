import 'dart:async';

import 'package:remote_control_device/core/async/monotonic_clock.dart';
import 'package:remote_control_device/core/async/timer_factory.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/battery_monitor.dart';
import 'package:remote_control_device/features/diagnostics/domain/usecases/publish_device_diagnostics.dart';

/// Where the reporter says what it decided. Never handed a credential: the
/// messages carry readings, outcomes and delays only.
typedef DiagnosticsLog = void Function(String message);

void _silent(String message) {}

/// The numbers of the reporting policy. The defaults are the application's;
/// tests shrink nothing — they move a manual clock instead.
class DiagnosticsReportingPolicy {
  const DiagnosticsReportingPolicy({
    this.settleDelay = const Duration(seconds: 5),
    this.minimumInterval = const Duration(seconds: 60),
    this.batteryLevelStep = 5,
    this.retryBackoff = const [
      Duration(minutes: 1),
      Duration(minutes: 2),
      Duration(minutes: 5),
      Duration(minutes: 10),
      Duration(minutes: 20),
    ],
    this.longestRateLimitWait = const Duration(minutes: 10),
  }) : assert(batteryLevelStep > 0, 'a step of 0 publishes every percent');

  /// How long a reason to publish waits before the publication leaves.
  ///
  /// Two jobs. It groups what arrives together — a charger plugged in moves
  /// the status and the level within a second — into one publication with the
  /// latest values. And it lets the work that matters go first: at startup
  /// and after a reconnection the remote session's authority is read over
  /// REST at once, and the socket's handshake and those reads are not made to
  /// share the radio with a diagnostics publication.
  final Duration settleDelay;

  /// The least time between two publications of this process, whatever
  /// prompted them — a new session, a login, the battery, a retry. One a
  /// minute at most, against the backend's 10 at once and one every 6 s.
  final Duration minimumInterval;

  /// How many percentage points the level must move, from the one last
  /// published, to be worth a publication on its own. A change of the
  /// charging state always is.
  final int batteryLevelStep;

  /// Waits after consecutive transient failures: five retries over about 38
  /// minutes. Once they run out the reporter stops trying on its own and
  /// waits for a reason: the backend reachable again, a login, a new session.
  final List<Duration> retryBackoff;

  /// The longest wait a `429` is allowed to impose. The backend asks for
  /// seconds; this only keeps an absurd answer from silencing the device.
  final Duration longestRateLimitWait;
}

/// Decides when the tablet publishes its diagnostics, and makes sure it never
/// publishes more, more often, or under another authorisation than it should.
///
/// It runs only between [start] and [stop] — while the device session is
/// READY — and each such stretch is one *generation*:
///
/// ```text
/// start()               a publication is owed: everything known, after the
///                       settle delay
/// onLogin()             a new Device JWT was issued (a renewal): owed again
/// battery reading       owed only if the charging state changed, or the level
///                       moved batteryLevelStep points from the last published
/// onBackendReachable()  the socket is back: what failed is tried again now
/// stop()                nothing more for this generation; a late answer to
///                       it changes nothing
/// ```
///
/// Whatever prompted it, a publication waits for [DiagnosticsReportingPolicy]:
/// the settle delay, the minimum interval since the previous one, and any wait
/// a `429` asked for. Reasons that arrive meanwhile are not queued: there is
/// one timer, at most one publication on the wire, and only the latest
/// reading is ever sent.
///
/// How a publication ends decides what follows:
///
/// ```text
/// 200 (applied or superseded)  done; published again only for a new reason
/// 429                          the backend's wait, then the latest reading
/// network, timeout, 5xx,       retried on the backoff; when it runs out,
/// a failed renewal             only a reason starts it again
/// 401 after the renewal,       nothing until the next login or session: no
/// not sent (no JWT)            login loop, nothing sent unauthorised
/// credential rejected          same; the session has been told and ends this
/// 400                          that reading is not repeated
/// 404, 409, other 4xx          nothing more in this generation (an older
///                              backend without the endpoint, say)
/// ```
///
/// What it never does: publish on a timer of its own, per video frame, per
/// heartbeat or per remote-control command; keep a queue; touch the remote
/// session, the screen, the accessibility service or the authority. A
/// publication authorises nothing, and nothing here waits for one.
class DiagnosticsReporter {
  DiagnosticsReporter({
    required PublishDeviceDiagnostics publish,
    required BatteryMonitor batteryMonitor,
    DiagnosticsReportingPolicy policy = const DiagnosticsReportingPolicy(),
    TimerFactory timerFactory = systemTimerFactory,
    MonotonicClock clock = systemMonotonicClock,
    DiagnosticsLog log = _silent,
  }) : _publish = publish,
       _batteryMonitor = batteryMonitor,
       _policy = policy,
       _timerFactory = timerFactory,
       _clock = clock,
       _log = log;

  final PublishDeviceDiagnostics _publish;
  final BatteryMonitor _batteryMonitor;
  final DiagnosticsReportingPolicy _policy;
  final TimerFactory _timerFactory;
  final MonotonicClock _clock;
  final DiagnosticsLog _log;

  // One generation: between start() and stop().

  /// Moves on every [start], [stop] and [close]. An answer that comes back
  /// under another number belongs to a generation that is over.
  int _generation = 0;
  bool _active = false;
  StreamSubscription<BatteryReading>? _batterySubscription;

  /// The latest battery reading of this generation.
  BatteryReading _reading = BatteryReading.unknown;

  /// What the backend last answered `200` to in this generation (or the
  /// reading a `400` refused, which is not repeated either). `null` until then.
  DeviceDiagnostics? _published;

  /// A publication is owed whatever the battery says: a new generation, a
  /// login.
  bool _forced = false;

  /// Consecutive transient failures of this generation.
  int _failures = 0;

  _Halt? _halt;

  // The process: every generation shares these.

  bool _inFlight = false;
  Duration? _lastAttemptAt;
  Duration? _notBefore;
  Timer? _timer;
  Duration? _timerDueAt;
  bool _closed = false;

  /// Between [start] and [stop].
  bool get isActive => _active;

  /// A publication is on the wire.
  bool get isPublishing => _inFlight;

  /// The device session became READY: a new generation, which owes a
  /// publication of everything known.
  void start() {
    if (_closed) return;
    _endGeneration();
    _generation++;
    _active = true;
    _forced = true;
    _reading = BatteryReading.unknown;
    _published = null;
    _failures = 0;
    _halt = null;
    // The first event is the current state, at once.
    _batterySubscription = _batteryMonitor.readings.listen(
      _onReading,
      onError: (Object _) {},
    );
    _log('session ready: diagnostics owed');
    _schedule(_policy.settleDelay);
  }

  /// The device session is no longer READY: nothing more is published for
  /// this generation, the battery is no longer watched, and whatever is on the
  /// wire will be ignored when it lands.
  void stop() {
    if (!_active) return;
    _endGeneration();
    _generation++;
    _log('session over: diagnostics stopped');
  }

  /// A new Device JWT was installed — a renewal, by any feature. The contract
  /// asks for a publication after every successful login. It also lifts a
  /// stop caused by a refused JWT: the new one deserves a try.
  void onLogin() {
    if (!_active || _halt == _Halt.refused) return;
    _halt = null;
    // The publication on the wire is the one that renewed the token, or one
    // that will reach the backend right after this login anyway.
    if (_inFlight) return;
    _forced = true;
    _restartRetries();
    _schedule(_policy.settleDelay);
  }

  /// The backend accepted the socket again. If something is still owed it is
  /// tried again now (after the settle delay, never ahead of the authority's
  /// REST reads), with a fresh backoff.
  void onBackendReachable() {
    if (!_active || _halt != null || _inFlight || !_due) return;
    _restartRetries();
    _schedule(_policy.settleDelay);
  }

  /// Ends everything for good. Nothing it holds survives, and nothing that
  /// lands afterwards does anything.
  Future<void> close() async {
    if (_closed) return;
    _endGeneration();
    _generation++;
    _closed = true;
  }

  void _onReading(BatteryReading reading) {
    if (!_active) return;
    _reading = reading;
    // Only a reporter at rest is woken by the battery. While a publication is
    // on the wire, waiting to leave, waiting out a 429, retrying or stopped,
    // the reading simply goes with the next attempt.
    if (_halt != null || _failures > 0 || _inFlight || _timer != null) return;
    if (!_due) return;
    _schedule(_policy.settleDelay);
  }

  /// Something must be published: a forced publication, or a reading that
  /// differs enough from what was last published.
  bool get _due => _forced || _isNews(_reading);

  bool _isNews(BatteryReading reading) {
    final published = _published;
    if (published == null) return false;
    final charging = reading.isCharging;
    if (charging != null && charging != published.isCharging) return true;
    final level = reading.level;
    if (level == null) return false;
    final before = published.batteryLevel;
    return before == null || (level - before).abs() >= _policy.batteryLevelStep;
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
    final lastAttempt = _lastAttemptAt;
    if (lastAttempt != null && due < lastAttempt + _policy.minimumInterval) {
      due = lastAttempt + _policy.minimumInterval;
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
    unawaited(_attempt());
  }

  Future<void> _attempt() async {
    // A publication still on the wire — this generation's or an older one's —
    // decides what follows when it lands.
    if (!_active || _closed || _inFlight || _halt != null) return;
    if (!_due) {
      _log('nothing changed enough since the last publication');
      return;
    }
    final generation = _generation;
    final battery = _reading;
    _inFlight = true;
    _lastAttemptAt = _clock();
    DiagnosticsPublication outcome;
    try {
      outcome = await _publish(battery: battery);
    } on Object catch (error) {
      // The use case never throws; if it ever did, it is not a reason to
      // hammer the backend or to stop for good.
      outcome = DiagnosticsFailed(
        ServerFailure(debugDetail: 'unexpected ${error.runtimeType}'),
      );
    } finally {
      _inFlight = false;
    }
    if (_closed) return;
    if (generation != _generation) {
      // Late: the generation it was made for is over, and its answer says
      // nothing about this one. If this one owes a publication, it can go now
      // — its own timer may have fired while this was on the wire.
      _log('answer for an ended session ignored');
      if (_active && _halt == null && _due) _schedule(Duration.zero);
      return;
    }
    _apply(outcome, battery);
  }

  void _apply(DiagnosticsPublication outcome, BatteryReading battery) {
    switch (outcome) {
      case DiagnosticsPublished(:final sent, :final applied):
        _log(
          applied
              ? 'published $sent'
              : 'superseded by a later publication: not repeated',
        );
        _settled(sent);
      case DiagnosticsNothingToPublish():
        _log('nothing known to publish');
        _settled(DeviceDiagnostics.fromReadings());
      case DiagnosticsRateLimited(:final retryAfter):
        final wait = _boundRateLimitWait(retryAfter);
        _notBefore = _clock() + wait;
        _log('rate limited: next attempt in ${wait.inSeconds} s');
        _schedule(Duration.zero);
      case DiagnosticsNotSent():
        _halt = _Halt.unauthorised;
        _log('not sent: no authorisation; waiting for the next login');
      case DiagnosticsFailed(:final failure):
        _failed(failure, battery);
    }
  }

  /// The backend has an answer for these values; publish again only for a new
  /// reason — including a reading that changed while this one was on the wire.
  void _settled(DeviceDiagnostics published) {
    _forced = false;
    _failures = 0;
    _published = published;
    if (_due) _schedule(_policy.settleDelay);
  }

  void _failed(Failure failure, BatteryReading battery) {
    final kind = _classify(failure);
    switch (kind) {
      case _FailureKind.transient:
        _failures++;
        final backoff = _policy.retryBackoff;
        if (_failures > backoff.length) {
          _log(
            '${failure.runtimeType}: retries exhausted; waiting for the '
            'backend to be reachable again',
          );
          return;
        }
        final delay = backoff[_failures - 1];
        _log(
          '${failure.runtimeType}: retry $_failures of ${backoff.length} '
          'in ${delay.inSeconds} s',
        );
        _schedule(delay);
      case _FailureKind.unauthorised:
        _halt = _Halt.unauthorised;
        _log('${failure.runtimeType}: waiting for the next login');
      case _FailureKind.payloadRefused:
        // The same values would be refused again. A further change is what
        // the next publication waits for.
        _log('${failure.runtimeType}: this reading is not repeated');
        _settled(DeviceDiagnostics.fromReadings(battery: battery));
      case _FailureKind.refused:
        _halt = _Halt.refused;
        _log('${failure.runtimeType}: not published again in this session');
    }
  }

  Duration _boundRateLimitWait(Duration wait) {
    if (wait < const Duration(seconds: 1)) return const Duration(seconds: 1);
    if (wait > _policy.longestRateLimitWait) {
      return _policy.longestRateLimitWait;
    }
    return wait;
  }

  void _endGeneration() {
    _active = false;
    _forced = false;
    _cancelTimer();
    final subscription = _batterySubscription;
    _batterySubscription = null;
    unawaited(subscription?.cancel());
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _timerDueAt = null;
  }
}

/// Why no publication is attempted until something specific happens.
enum _Halt {
  /// No Device JWT, a JWT refused even after a renewal, or the credential
  /// rejected. Lifted by the next login or the next generation.
  unauthorised,

  /// The backend refused the request itself (`404`, `409`, another `4xx`).
  /// Lifted only by the next generation.
  refused,
}

enum _FailureKind { transient, unauthorised, payloadRefused, refused }

_FailureKind _classify(Failure failure) => switch (failure) {
  NetworkFailure() || StorageFailure() => _FailureKind.transient,
  // `null`: a body that could not be read, or a redirect — an intermediary.
  // `429` here is one without the backend's code, also an intermediary's.
  ServerFailure(:final statusCode) =>
    statusCode == null ||
            statusCode >= 500 ||
            statusCode == 408 ||
            statusCode == 429
        ? _FailureKind.transient
        : _FailureKind.refused,
  AuthFailure() || CredentialRejectedFailure() => _FailureKind.unauthorised,
  ValidationFailure() => _FailureKind.payloadRefused,
  NotFoundFailure() || ConflictFailure() => _FailureKind.refused,
};
