import 'dart:async';

import 'package:remote_control_device/core/async/monotonic_clock.dart';
import 'package:remote_control_device/core/async/timer_factory.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/issued_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/ice_configuration_source.dart';
import 'package:remote_control_device/features/webrtc/domain/repositories/ice_configuration_repository.dart';

/// Asks the backend for the ICE configuration of every peer connection, and
/// decides what to do when it cannot answer.
///
/// ```text
/// obtain
///   ├── issued        ──> that one, and it is kept
///   ├── refused       ──> denied; nothing is kept
///   └── anything else (no network, timeout, 5xx, 429, a malformed body)
///         ├── one of this session is kept and still valid ──> that one
///         └── none ──> asked again on a short backoff, within [budget]
///                        └── budget spent ──> not obtained
/// ```
///
/// **Asked every time.** The contract recommends one request per peer
/// connection, and it is what makes a recovery after an hour work: the
/// credentials it gets are new whatever happened to the old ones. Nothing is
/// renewed by a timer — a running connection has no use for new credentials —
/// so a session that never renegotiates makes exactly one request.
///
/// **Kept as a fallback only.** Credentials already issued to this session stay
/// good until they expire, so a backend that cannot answer during a recovery
/// does not cost the assistance. They are used again only if they belong to the
/// same session, were issued under the device authorisation in force (the token
/// store's `epoch`), and have more than [reuseMargin] left.
///
/// **Never less than what the backend says.** When there is neither an answer
/// nor a valid one kept, no configuration is made up: connecting without TURN
/// because the backend was busy would fail silently on exactly the networks
/// that need it.
///
/// Memory only. Nothing here is written anywhere, and the log carries counts,
/// protocols and validity — never a URL, a username or a credential.
class RemoteSessionIceConfigurations implements IceConfigurationSource {
  RemoteSessionIceConfigurations({
    required IceConfigurationRepository repository,
    required DeviceTokenStore tokenStore,
    WebRtcIceConfiguration whenBackendHasNone =
        const WebRtcIceConfiguration.none(),
    MonotonicClock elapsed = systemMonotonicClock,
    TimerFactory timerFactory = systemTimerFactory,
    void Function(String message)? log,
    Duration attemptTimeout = defaultAttemptTimeout,
    Duration budget = defaultBudget,
    List<Duration> backoff = defaultBackoff,
    Duration reuseMargin = defaultReuseMargin,
  }) : assert(backoff.isNotEmpty, 'a retry needs a delay'),
       _repository = repository,
       _tokenStore = tokenStore,
       _whenBackendHasNone = whenBackendHasNone,
       _elapsed = elapsed,
       _timerFactory = timerFactory,
       _log = log ?? _silent,
       _attemptTimeout = attemptTimeout,
       _budget = budget,
       _backoff = backoff,
       _reuseMargin = reuseMargin;

  /// How long one request may take. A backend that answers does it in well
  /// under a second, the login of an expired Device JWT included; waiting
  /// longer would spend the time a second attempt could use.
  static const Duration defaultAttemptTimeout = Duration(seconds: 3);

  /// How long a negotiation waits for its configuration in all.
  ///
  /// The console gives a recovery offer 10 s to be answered before it makes
  /// another one (`defaultRecoveryAnswerDeadline`, WEB), and an answer that
  /// comes later is for a connection it has replaced. 8 s leave it time to be
  /// created and relayed: 0.5 s from the offer on the T10A with the capture
  /// running. The next offer asks again, so giving up costs an attempt and not
  /// the assistance.
  static const Duration defaultBudget = Duration(seconds: 8);

  /// The waits between attempts. The last one repeats until [budget] ends
  /// them: six requests at most for one offer, of the twenty in a row the
  /// backend allows.
  static const List<Duration> defaultBackoff = [
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];

  /// The validity credentials must have left to be used again.
  ///
  /// They are presented to the TURN server when candidates are gathered, once
  /// the answer is applied — and the user may first have to answer Android's
  /// screen dialog. Two minutes is what the backend gives them to do it in a
  /// session that is starting (`REMOTE_SESSION_CONNECTING_TTL`).
  static const Duration defaultReuseMargin = Duration(minutes: 2);

  /// A wait the backend cannot be asking for: its limit frees one request
  /// every 3 s. Keeps a wrong value from silencing the next negotiations.
  static const Duration _maxRetryAfter = Duration(seconds: 30);

  final IceConfigurationRepository _repository;
  final DeviceTokenStore _tokenStore;

  /// Used when the backend answered that it has no server at all, and only
  /// then. See `AppConfig.webRtcStunUrl`.
  final WebRtcIceConfiguration _whenBackendHasNone;

  /// Counts deep sleep on Android: a tablet that slept an hour has credentials
  /// an hour older.
  final MonotonicClock _elapsed;
  final TimerFactory _timerFactory;
  final void Function(String message) _log;
  final Duration _attemptTimeout;
  final Duration _budget;
  final List<Duration> _backoff;
  final Duration _reuseMargin;

  _PendingRequest? _pending;
  _KeptConfiguration? _kept;

  /// No request leaves before this instant: the backend said so (`429`). It is
  /// the device's limit, not a session's, so it outlives both.
  Duration _notBefore = Duration.zero;

  @override
  Future<IceConfigurationOutcome> obtain(String remoteSessionId) {
    final running = _pending;
    if (running != null &&
        running.remoteSessionId == remoteSessionId &&
        running.epoch == _tokenStore.epoch) {
      _log('ice configuration already being asked for $remoteSessionId');
      return running.outcome;
    }
    abandon();

    final pending = _PendingRequest(remoteSessionId, _tokenStore.epoch);
    _pending = pending;
    unawaited(_run(pending));
    return pending.outcome;
  }

  @override
  void abandon() {
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    _log('ice configuration for ${pending.remoteSessionId} abandoned');
    pending.abandon();
  }

  @override
  void keepOnly(String? remoteSessionId) {
    if (_pending?.remoteSessionId != remoteSessionId) abandon();
    if (_kept?.remoteSessionId != remoteSessionId) _kept = null;
  }

  Future<void> _run(_PendingRequest pending) async {
    IceConfigurationOutcome outcome;
    try {
      outcome = await _resolve(pending);
    } catch (_) {
      // Not a path of this class; whatever it was, it is not a configuration,
      // and the negotiation must not be left waiting. Nothing is printed: an
      // exception here could quote the response.
      outcome = const IceConfigurationNotObtained();
    }
    if (pending.isAbandoned) return;
    if (identical(_pending, pending)) _pending = null;
    pending.complete(outcome);
  }

  Future<IceConfigurationOutcome> _resolve(_PendingRequest pending) async {
    final sessionId = pending.remoteSessionId;
    final deadline = _elapsed() + _budget;

    for (var attempt = 0; ; attempt++) {
      final wait = _waitBefore(attempt);
      if (wait > Duration.zero) {
        // Something already said no for now: what is kept is used before
        // waiting for anything.
        final kept = _usableKept(pending);
        if (kept != null) return kept;
        if (_elapsed() + wait >= deadline) {
          _log(
            'ice configuration not obtained for $sessionId '
            'after $attempt attempt(s)',
          );
          return const IceConfigurationNotObtained();
        }
        await pending.pause(wait, _timerFactory);
        if (pending.isAbandoned) return const IceConfigurationAbandoned();
      }

      final askedAt = _elapsed();
      final answer = await _ask(pending, deadline - askedAt);
      if (pending.isAbandoned) return const IceConfigurationAbandoned();

      switch (answer) {
        case IceConfigurationIssued(:final issued):
          if (pending.epoch != _tokenStore.epoch) {
            return _withdrawn(sessionId);
          }
          return IceConfigurationReady(_keep(pending, issued, askedAt));

        case IceConfigurationRefused(:final reason):
          _kept = null;
          _log('ice configuration refused for $sessionId (${reason.name})');
          return IceConfigurationDenied(reason);

        case IceConfigurationWithdrawn():
          return _withdrawn(sessionId);

        case IceConfigurationUnavailable(:final retryAfter):
          _log(
            'ice configuration unavailable for $sessionId '
            '(attempt ${attempt + 1}'
            '${retryAfter == null ? '' : ', retry after ${retryAfter.inSeconds} s'})',
          );
          if (retryAfter != null) {
            _notBefore =
                _elapsed() +
                (retryAfter > _maxRetryAfter ? _maxRetryAfter : retryAfter);
          }

        case IceConfigurationMalformed():
          _log(
            'ice configuration for $sessionId does not match the contract '
            '(attempt ${attempt + 1})',
          );
      }
    }
  }

  /// How long to wait before [attempt], counted from zero: its step of the
  /// backoff, or what is left of the wait the backend asked for if longer.
  Duration _waitBefore(int attempt) {
    final step = attempt == 0
        ? Duration.zero
        : _backoff[attempt <= _backoff.length
              ? attempt - 1
              : _backoff.length - 1];
    final asked = _notBefore - _elapsed();
    return asked > step ? asked : step;
  }

  /// One request, for as long as one may take. What arrives after that is
  /// dropped, and the request cancelled.
  Future<IceConfigurationAnswer> _ask(
    _PendingRequest pending,
    Duration remaining,
  ) async {
    final overdue = pending.deadlineIn(
      remaining < _attemptTimeout ? remaining : _attemptTimeout,
      _timerFactory,
    );
    try {
      return await Future.any([
        _repository.request(pending.remoteSessionId, abandoned: overdue),
        overdue.then((_) => const IceConfigurationUnavailable()),
      ]);
    } finally {
      pending.cancelDeadline();
    }
  }

  IceConfigurationOutcome _withdrawn(String sessionId) {
    _kept = null;
    _log('ice configuration dropped: the device authorisation is gone');
    return const IceConfigurationNotObtained();
  }

  WebRtcIceConfiguration _keep(
    _PendingRequest pending,
    IssuedIceConfiguration issued,
    Duration askedAt,
  ) {
    final fromBackend = issued.configuration;
    final configuration = fromBackend.iceServers.isEmpty
        ? _whenBackendHasNone
        : fromBackend;
    final ttl = issued.ttl;
    _kept = _KeptConfiguration(
      remoteSessionId: pending.remoteSessionId,
      epoch: pending.epoch,
      configuration: configuration,
      // Counted from before the request left, so the time it took is never
      // counted as validity.
      validUntil: ttl == null ? null : askedAt + ttl,
    );
    _log(
      'ice configuration issued for ${pending.remoteSessionId}: '
      '${configuration.summary}'
      '${ttl == null ? '' : ', valid for ${ttl.inSeconds} s'}',
    );
    return configuration;
  }

  IceConfigurationReady? _usableKept(_PendingRequest pending) {
    final kept = _kept;
    if (kept == null) return null;
    final validUntil = kept.validUntil;
    if (kept.remoteSessionId != pending.remoteSessionId ||
        kept.epoch != _tokenStore.epoch ||
        (validUntil != null && _elapsed() + _reuseMargin >= validUntil)) {
      _kept = null;
      return null;
    }
    _log(
      'ice configuration of ${pending.remoteSessionId} used again: the one '
      'issued before is still valid',
    );
    return IceConfigurationReady(kept.configuration);
  }

  static void _silent(String _) {}
}

/// A configuration issued earlier, with what decides whether it still counts.
class _KeptConfiguration {
  const _KeptConfiguration({
    required this.remoteSessionId,
    required this.epoch,
    required this.configuration,
    required this.validUntil,
  });

  final String remoteSessionId;
  final int epoch;
  final WebRtcIceConfiguration configuration;

  /// On the clock of the owner. `null`: nothing in it expires.
  final Duration? validUntil;
}

/// One `obtain` being answered: its outcome, and the one timer it waits on.
class _PendingRequest {
  _PendingRequest(this.remoteSessionId, this.epoch);

  final String remoteSessionId;

  /// The device authorisation it started under.
  final int epoch;

  final Completer<IceConfigurationOutcome> _outcome =
      Completer<IceConfigurationOutcome>();
  Completer<void>? _waiting;
  Timer? _timer;

  bool isAbandoned = false;

  Future<IceConfigurationOutcome> get outcome => _outcome.future;

  void complete(IceConfigurationOutcome outcome) {
    if (!_outcome.isCompleted) _outcome.complete(outcome);
  }

  /// Completes after [duration], or at once when this is abandoned.
  Future<void> pause(Duration duration, TimerFactory timerFactory) =>
      deadlineIn(duration, timerFactory);

  Future<void> deadlineIn(Duration duration, TimerFactory timerFactory) {
    cancelDeadline();
    final waiting = Completer<void>();
    _waiting = waiting;
    _timer = timerFactory(duration, () {
      if (!waiting.isCompleted) waiting.complete();
    });
    return waiting.future;
  }

  void cancelDeadline() {
    _timer?.cancel();
    _timer = null;
    _waiting = null;
  }

  void abandon() {
    isAbandoned = true;
    _timer?.cancel();
    _timer = null;
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
    complete(const IceConfigurationAbandoned());
  }
}
