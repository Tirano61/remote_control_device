import 'dart:async';
import 'dart:developer' as developer;

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:remote_control_device/core/async/timer_factory.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_ended_by.dart';
import 'package:remote_control_device/features/remote_session/domain/entities/remote_session_status.dart';
import 'package:remote_control_device/features/remote_session/domain/storage/ended_remote_session_store.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';

part 'remote_session_event.dart';
part 'remote_session_state.dart';

/// Owns the remote assistance session, under the same rule as the support
/// flow:
///
/// ```text
/// REST is the state. Realtime only says "look again".
/// ```
///
/// Every state this bloc emits comes from a remote-session payload the backend
/// returned. `remote-session:created` never produces [RemoteSessionConnecting]
/// by itself — it produces a `GET /device/remote-sessions/current`, and *that*
/// answer decides. The price is one extra call per event; what it buys is that
/// a tablet which was asleep, offline, or simply restarted ends up in the same
/// state as one that received every event, because the recovery path and the
/// happy path are the same code.
///
/// The second rule is that nothing is ever *invented*. A call that fails
/// because the network is down leaves a live session exactly where it was: the
/// user is told the connection is being retried, never that the technician
/// hung up.
///
/// The third rule is the exception to "the backend decides", and it only ever
/// points one way: **anything that withdraws the technician's access may act
/// before REST answers; nothing that grants it may.** Three things withdraw it:
///
/// ```text
/// FINALIZAR here             ──> RemoteSessionEndedLocally, at once, for good
///   POST close  200, this id, CLOSED, endedAt
///                            ──> confirmed: Idle, whoever closed it first
///                                (the close is idempotent: endedBy may be
///                                DEVICE, TECHNICIAN or SYSTEM)
///   POST close  200 that says anything else (another id, a live status,
///               no endedAt)  ──> not a confirmation; /current decides
///   POST close  404 / 409    ──> /current decides whether it is confirmed
///   POST close  anything else (network, timeout, 5xx, 401, 400)
///                            ──> still ended here; confirmation pending
///
/// remote-session:closed for the session held (TECHNICIAN or SYSTEM)
///                            ──> RemoteSessionClosedRemotely, at once, for
///                                good; then /current
///
/// the realtime channel lost  ──> the session stays live but SUSPENDED: no
///                                command runs. `/current` is re-read with
///                                backoff ([defaultAuthorityRetryBackoff]); an
///                                answer without this session live ends it at
///                                once. Peer and screen are kept for at most
///                                [authorityGracePeriod]; if the session is not
///                                confirmed again by then, it is ended here —
///                                torn down exactly as FINALIZAR would, but
///                                *without* a close: the backend closes it on
///                                its own (SYSTEM).
/// ```
///
/// And one thing grants it back: a `/current` read that *started after* the
/// realtime channel last came up, answering the same session `ACTIVE`. A read
/// that started earlier, one that failed, or one that answers while the channel
/// is down again confirms nothing — see [_authorityEpoch].
///
/// Sessions ended here or closed by the backend are remembered (in memory, and
/// the former also in an [EndedRemoteSessionStore] until the backend confirms
/// it), so neither a late answer, an event nor a restart of the application
/// can hand them back as live.
class RemoteSessionBloc extends Bloc<RemoteSessionEvent, RemoteSessionState> {
  RemoteSessionBloc({
    required LoadCurrentRemoteSession loadCurrentRemoteSession,
    required CloseRemoteSession closeRemoteSession,
    required EndedRemoteSessionStore endedSessionStore,
    Duration authorityGracePeriod = defaultAuthorityGracePeriod,
    List<Duration> authorityRetryBackoff = defaultAuthorityRetryBackoff,
    Duration authorityReadPatience = defaultAuthorityReadPatience,
    int maxReadsOnTheWire = defaultMaxReadsOnTheWire,
    Duration cueRetryBudget = defaultCueRetryBudget,
    TimerFactory timerFactory = systemTimerFactory,
  }) : assert(maxReadsOnTheWire > 0, 'a read must be allowed'),
       _loadCurrentRemoteSession = loadCurrentRemoteSession,
       _closeRemoteSession = closeRemoteSession,
       _endedSessionStore = endedSessionStore,
       _authorityGracePeriod = authorityGracePeriod,
       _authorityRetryBackoff = List.unmodifiable(authorityRetryBackoff),
       _authorityReadPatience = authorityReadPatience,
       _maxReadsOnTheWire = maxReadsOnTheWire,
       _cueRetryBudget = cueRetryBudget,
       _timerFactory = timerFactory,
       super(const RemoteSessionInitial()) {
    on<RemoteSessionSyncRequested>(_onSyncRequested);
    on<RemoteSessionAnnounced>(_onAnnounced);
    on<RemoteSessionActivationAnnounced>(_onActivationAnnounced);
    on<RemoteSessionClosureAnnounced>(_onClosureAnnounced);
    on<RemoteSessionCloseRequested>(_onCloseRequested);
    on<RemoteSessionResetRequested>(_onResetRequested);
    on<RemoteSessionAuthorityChannelChanged>(_onAuthorityChannelChanged);
    on<_RemoteSessionAuthorityGraceExpired>(_onAuthorityGraceExpired);
    on<_RemoteSessionAuthorityRetryDue>(_onAuthorityRetryDue);
  }

  /// The backend's own grace for a side that left an `ACTIVE` session
  /// (`REMOTE_SESSION_DISCONNECT_GRACE_MS`, 60 s by default in REALTIME.md).
  /// Counted by the backend from the moment *it* sees this device's last
  /// joined socket go; if the device has not joined again by then, the backend
  /// closes the session with `SYSTEM`.
  static const Duration backendDisconnectGrace = Duration(seconds: 60);

  /// How long a live session may stay [RemoteSessionAuthority.suspended]
  /// before the tablet ends it by itself: [backendDisconnectGrace] + 15 s.
  ///
  /// Counted from the moment *this tablet* noticed it could no longer confirm
  /// the session — not from when the backend noticed, which may be earlier or
  /// later (up to a ping timeout, ~45 s with Socket.IO defaults). The two
  /// clocks are never compared.
  ///
  /// It is a backstop, not the normal way a lost session ends:
  ///
  /// * control is suspended for the whole window, from its first instant,
  ///   whatever the window is. The window only bounds how long the *screen*
  ///   may keep flowing to a peer the tablet cannot vouch for;
  /// * while the backend can be reached, it decides: a suspended session is
  ///   re-read with backoff, and the `SYSTEM` close the backend makes 60 s
  ///   after noticing is seen by the next read, at most one backoff step
  ///   later;
  /// * not shorter than [backendDisconnectGrace]: a tablet that noticed the
  ///   loss together with the backend must not give up on a session the
  ///   backend would still let it rejoin. The old 45 s did (M1, Prompt 38);
  /// * the 15 s over it cover the backend noticing a clean drop slightly
  ///   later than the tablet, plus one backoff step (8 s) and the round trip
  ///   of the read that sees the `SYSTEM` close — so when the backend is
  ///   reachable, the backend's close, not this timer, ends the session;
  /// * it is not restarted by a socket that flaps, by a reconnection whose
  ///   read fails, or by a read answering `ACTIVE` while the socket is down.
  static const Duration defaultAuthorityGracePeriod = Duration(seconds: 75);

  /// Delays between re-reads of `/current` while a session is suspended. The
  /// last one repeats. Restarted whenever the realtime channel changes, so
  /// the read after a reconnection is retried promptly if it fails.
  ///
  /// Before Prompt 38 nothing retried: one failed read after a reconnection
  /// left the session suspended — with the socket up and REST working again —
  /// until the grace period ended it (M1).
  static const List<Duration> defaultAuthorityRetryBackoff = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];

  /// How long a `/current` read of the current channel epoch holds back the
  /// re-reads of a suspended session while it waits for its answer.
  ///
  /// The backend answers this read in tens of milliseconds, through the dev
  /// tunnel in a few hundred. One still unanswered after 4 s is lost on the
  /// way — a connection reused across a network change, a SYN into a
  /// half-configured Wi-Fi — and would otherwise hold the session suspended
  /// until the HTTP timeouts end it (10 s to connect, 15 s to receive). It is
  /// not abandoned: its answer is still weighed when it comes, under the same
  /// rules as any other. It only stops being a reason not to ask again (R2 of
  /// the Prompt 44 audit, Prompt 46).
  static const Duration defaultAuthorityReadPatience = Duration(seconds: 4);

  /// At most this many `/current` reads on the wire at once for re-reads of a
  /// suspended session. Hung reads end by the HTTP timeouts, so this bounds
  /// how many a network that swallows every request can pile up. The read a
  /// reconnection makes is never held back by it.
  static const int defaultMaxReadsOnTheWire = 3;

  /// The backend closes a session that is still `CONNECTING` this long after
  /// it was created (`endedBy: SYSTEM`, REALTIME.md).
  static const Duration backendConnectingTtl = Duration(seconds: 120);

  /// How long a session named by a realtime cue is re-read, when the read the
  /// cue caused did not reach the backend: [backendConnectingTtl] + 15 s,
  /// counted from the cue.
  ///
  /// A cue (`remote-session:created`, `remote-session:active`) is news about
  /// one session that only a read can establish. Before Prompt 47 a cue whose
  /// read failed — a 503, a 10 s connect timeout — was simply lost while the
  /// session was not suspended: the tablet stayed CONNECTING, with no control,
  /// until some other cue happened to read again. Now that read is repeated
  /// on the suspension's own backoff ([defaultAuthorityRetryBackoff]) until a
  /// read that left after the cue reaches the backend.
  ///
  /// Not forever: a session announced by a creation is closed by the backend
  /// within [backendConnectingTtl], and the 15 s over it cover one backoff
  /// step and the read that would see that close. Past it the re-reads stop
  /// and the state stays what it was — no control is granted by giving up —
  /// until the next cue reads again. A closure meanwhile still arrives over the
  /// socket, which is up: this only happens with the socket up and REST down.
  static const Duration defaultCueRetryBudget = Duration(seconds: 135);

  static const String _loggerName = 'remote-session';

  final LoadCurrentRemoteSession _loadCurrentRemoteSession;
  final CloseRemoteSession _closeRemoteSession;
  final EndedRemoteSessionStore _endedSessionStore;
  final Duration _authorityGracePeriod;
  final List<Duration> _authorityRetryBackoff;
  final Duration _authorityReadPatience;
  final int _maxReadsOnTheWire;
  final Duration _cueRetryBudget;
  final TimerFactory _timerFactory;

  /// Bumped when the device identity is dropped. An answer that arrives after
  /// that belongs to a device this installation no longer is, so it is
  /// discarded instead of being written over the cleared state.
  int _generation = 0;

  /// Every session the user ended on this tablet while this bloc lived, plus
  /// the one recovered from [_endedSessionStore]. Only ever added to: this is
  /// what makes ending an assistance monotonic. A session in here is never
  /// mapped to a live state again, whatever the backend answers about it.
  final Set<String> _endedHere = <String>{};

  /// Why each session in [_endedHere] was ended here, when this run knows.
  final Map<String, RemoteSessionLocalEndReason> _endReasons = {};

  /// Every session `remote-session:closed` named, with who closed it. `CLOSED`
  /// is terminal at the backend, so an id in here can never legitimately be
  /// live again: a read answering otherwise is a read that was overtaken.
  final Map<String, RemoteSessionEndedBy> _closedRemotely = {};

  /// Who closed the session this tablet was last taking part in, when it was
  /// closed from the other side. Shown by [RemoteSessionIdle]; cleared when
  /// another session begins or the user ends one here.
  RemoteSessionEndedBy? _lastClosure;

  /// Whether the session this tablet was last taking part in ended while its
  /// authority was suspended, with nobody saying who closed it. Shown through
  /// [RemoteSessionIdle.interrupted].
  bool _interrupted = false;

  /// The session [_endedSessionStore] holds, as far as this bloc knows: ended
  /// here and not yet confirmed `CLOSED` by the backend.
  String? _pendingConfirmation;

  /// The one read of [_endedSessionStore] per application run. Every path that
  /// maps a backend answer waits for it first, so a session ended before a
  /// restart is already known when `/current` first returns it.
  Future<void>? _markerLoaded;

  /// Sessions this run recorded as held in [_endedSessionStore] before
  /// granting anything in them. Only these can be confirmed: a session whose
  /// record could not be written would be resumed by the next start if this
  /// run's FINALIZAR failed to be written too, so it is never controlled
  /// (A3 of the Prompt 44 audit).
  final Set<String> _recordedHeld = <String>{};

  /// The session the store names as held, as far as this bloc knows.
  String? _heldInStore;

  /// The store could not be read at start: nothing tells which session an
  /// earlier run took part in or ended. Fail closed: the first answer of this
  /// run that reaches the backend refuses whatever session it shows live, as
  /// not resumable. Sessions that begin after it go the normal way.
  bool _startUnverified = false;

  /// The close currently on its way to the backend, if any. An identity token
  /// rather than a flag, so a close abandoned by a reset cannot clear the flag
  /// of one started after it.
  Object? _confirming;

  /// Whether the realtime channel — the backend's only way to tell this tablet
  /// that a session was closed — is up. `false` until told otherwise: a live
  /// session read before the channel exists is not confirmed.
  bool _authorityChannelUp = false;

  /// Moves whenever what a read could confirm changes: the channel going down,
  /// the channel coming up, a closure, a reset. A read remembers the value it
  /// started with, and only a read whose value is still current, with the
  /// channel up, confirms a session. So a `GET /current` that was already in
  /// flight when the socket dropped (or when it came back) cannot restore
  /// control with an answer the backend gave before.
  int _authorityEpoch = 0;

  /// The grace period running for a suspended session, if any.
  Timer? _graceTimer;
  String? _graceSessionId;

  /// The next re-read of a suspended session, if one is scheduled, and how
  /// many have been made since the channel last changed.
  Timer? _retryTimer;
  int _retryAttempt = 0;

  /// `/current` reads on the wire, by the number they left with.
  ///
  /// Only a *young* read of the *current* channel epoch holds back the
  /// re-reads of a suspended session ([_retryHeldBack]): it can still confirm
  /// the session, and stacking another one on it would only repeat it. A read
  /// that left in an earlier epoch can never confirm anything ([_authorityFor])
  /// and holds back nothing; neither does one that has waited longer than
  /// [_authorityReadPatience]. Before Prompt 46 any read in flight held them
  /// back until it answered, so one lost on the way during a network cut kept
  /// a session suspended for up to the HTTP timeouts after the socket was back
  /// (R2 of the Prompt 44 audit). Nothing is cancelled: every answer is still
  /// weighed when it arrives, and a late one may still prove a session over.
  final Map<int, _ReadOnTheWire> _readsOnTheWire = {};

  /// A re-read came due while held back by a young read; it is made as soon
  /// as that read answers or stops being young.
  bool _rereadDeferred = false;

  /// The number of the last `/current` read started. Every read takes the
  /// next one just before it goes on the wire, so the numbers are the order in
  /// which the reads *left* — not the order in which they answer, which
  /// nothing guarantees. See [_adoptAnswer].
  int _readSequence = 0;

  /// The newest read, by that number, whose answer reached the backend and was
  /// taken into account. An answer from a read older than this one has been
  /// overtaken: what it says is at most as recent as what is already known.
  int _newestAnsweredRead = 0;

  /// For every session a read returned live, the value [_readSequence] had
  /// when that answer arrived. A read numbered above it left after this tablet
  /// already knew the session, so the backend served it while the session
  /// existed; if that read answers without the session, the session is over
  /// (`CLOSED` is terminal), whatever order the answers come in. A read
  /// numbered at or below it may have been served before the session was
  /// created, and its "no session" proves nothing.
  final Map<String, int> _knownSince = {};

  /// Sessions an answer *proved* are no longer live at the backend: a read
  /// that left after the session was known came back without it, or this
  /// device's close was confirmed. Like [_closedRemotely], only ever added to:
  /// no later answer — however it was ordered — makes one of them live again.
  final Set<String> _goneAtBackend = {};

  /// The session a realtime cue named whose news no read has established yet
  /// (Prompt 47), if any.
  ///
  /// It is the second reason, besides a suspended session, for the re-reads
  /// below — the same timer, backoff, patience and bound on reads on the wire,
  /// not a second scheduler. It grants nothing: the reads it causes are
  /// weighed like any other, and only they can confirm a session.
  ///
  /// ```text
  /// settled   a read that left after the cue reaches the backend, whatever
  ///           it answers (ACTIVE, CONNECTING, another session, none)
  /// dropped   the read is refused rather than failed (401, rejected
  ///           credential, 403, 400, 404, 409): repeating it changes nothing
  ///           FINALIZAR, a closure of that session, the session over for
  ///           any other reason, the identity reset, the bloc closed
  ///           [defaultCueRetryBudget] after the cue
  /// ```
  _PendingCue? _cue;

  // ------------------------------------------------------------- authority

  /// The realtime channel came up or went down.
  ///
  /// Going down suspends a live session at once, before anything is awaited:
  /// whatever the technician sends from now on is refused, a remote touch is
  /// let go, and queued commands are dropped. Coming up confirms nothing by
  /// itself; the read that follows it does.
  void _onAuthorityChannelChanged(
    RemoteSessionAuthorityChannelChanged event,
    Emitter<RemoteSessionState> emit,
  ) {
    if (event.available == _authorityChannelUp) return;
    _authorityChannelUp = event.available;
    _authorityEpoch++;
    // A new channel state is a new situation: back to the shortest delay, so
    // the read that follows a reconnection is retried promptly if it fails.
    _cancelRetry();
    _retryAttempt = 0;

    final current = state;
    if (current is RemoteSessionLive && !current.isSuspended) {
      _log(
        'authority over ${current.session.id} suspended: the realtime '
        'channel is ${event.available
            ? 'back but not reconciled'
            : event.heartbeatOverdue
            ? 'silent (heartbeat overdue)'
            : 'down'}',
      );
      emit(_withAuthority(current, RemoteSessionAuthority.suspended));
    }
    _ensureRetry(state);
  }

  /// A scheduled re-read of a suspended session, or of a session a cue named
  /// whose read failed ([_cue]).
  ///
  /// It confirms under the same rule as any other read — the channel up and
  /// the read started after it came up — and ends the session the way any
  /// other read does: by the backend no longer returning it live. With the
  /// channel down it confirms nothing, but it still finds a session the
  /// backend closed (`SYSTEM`, or the technician) while the
  /// `remote-session:closed` event could not reach this tablet.
  Future<void> _onAuthorityRetryDue(
    _RemoteSessionAuthorityRetryDue event,
    Emitter<RemoteSessionState> emit,
  ) async {
    final current = state;
    if (!_needsReread(current)) return;
    if (_confirmInFlight) return;
    // A young read of this epoch is already asking the same question; the
    // re-read waits for it to answer or to stop being young.
    if (_retryHeldBack) {
      _rereadDeferred = true;
      return;
    }
    _rereadDeferred = false;
    _retryAttempt++;
    final cue = _cue;
    _log(
      current is RemoteSessionLive && current.isSuspended
          ? 'authority over ${current.session.id} still suspended: re-reading '
                '(attempt $_retryAttempt)'
          : 'the ${cue?.kind} of ${cue?.remoteSessionId} is not read yet: '
                're-reading (attempt $_retryAttempt)',
    );
    await _syncAndReconcile(emit);
  }

  /// The grace period of a suspended session ran out.
  ///
  /// The session is ended here and torn down through the same path as
  /// FINALIZAR: it joins the ended set and the persistent marker is written.
  /// An assistance whose authorisation could not be confirmed for this long is
  /// not resumed, and a new one needs a new request and a new consent.
  ///
  /// What it does *not* do is send `POST /device/remote-sessions/:id/close`.
  /// That call is recorded as `endedBy: DEVICE` — the user pressed FINALIZAR —
  /// and the user did not. The device no longer takes part in the session (it
  /// joins the signaling room only of a session it has confirmed), so the
  /// backend closes it on its own with `SYSTEM`, which is what happened. See
  /// [_syncAndReconcile].
  Future<void> _onAuthorityGraceExpired(
    _RemoteSessionAuthorityGraceExpired event,
    Emitter<RemoteSessionState> emit,
  ) async {
    final current = state;
    if (current is! RemoteSessionLive ||
        current.session.id != event.remoteSessionId ||
        !current.isSuspended) {
      return;
    }
    _log(
      'authority over ${current.session.id} not confirmed within '
      '${_authorityGracePeriod.inSeconds} s: ending it on this tablet '
      '(no close sent: the backend closes it as SYSTEM)',
    );
    await _endHere(
      emit,
      current.session.id,
      reason: RemoteSessionLocalEndReason.authorityLost,
    );
  }

  /// Starts, keeps or cancels the grace period and the re-reads after every
  /// state change.
  ///
  /// The grace period runs from the first moment a live session is suspended
  /// and is *not* restarted by later suspended states of the same session — a
  /// reconnection whose read fails, a socket that flaps, or a read answering
  /// `ACTIVE` while the channel is down does not buy more time.
  ///
  /// A session only waiting for the read of a cue ([_cue]) has no grace
  /// period: it is not suspended, nothing it was granted is in doubt, and
  /// giving up on it ends nothing (see [defaultCueRetryBudget]).
  @override
  void onChange(Change<RemoteSessionState> change) {
    super.onChange(change);
    final next = change.nextState;
    _logAuthorityChange(change.currentState, next);
    if (next is RemoteSessionLive && next.isSuspended) {
      final id = next.session.id;
      if (_graceTimer == null || _graceSessionId != id) {
        _cancelGrace();
        _graceSessionId = id;
        _graceTimer = _timerFactory(_authorityGracePeriod, () {
          _graceTimer = null;
          if (!isClosed) add(_RemoteSessionAuthorityGraceExpired(id));
        });
      }
      // `state` is still the previous one while onChange runs.
      _ensureRetry(next);
    } else {
      _cancelGrace();
      if (_needsReread(next)) {
        _ensureRetry(next);
      } else {
        _cancelRetry();
        _retryAttempt = 0;
      }
    }
  }

  /// One line per change of what the technician may do, for the timelines of
  /// a physical run: a live session's status or authority, or leaving it.
  void _logAuthorityChange(RemoteSessionState from, RemoteSessionState to) {
    if (to is RemoteSessionLive) {
      if (from is RemoteSessionLive &&
          from.session.id == to.session.id &&
          from.session.status == to.session.status &&
          from.authority == to.authority) {
        return;
      }
      _log(
        'session ${to.session.id} ${to.session.status.name}, authority '
        '${to.authority.name}',
      );
    } else if (from is RemoteSessionLive) {
      _log('session ${from.session.id} no longer live: ${to.runtimeType}');
    }
  }

  void _cancelGrace() {
    _graceTimer?.cancel();
    _graceTimer = null;
    _graceSessionId = null;
  }

  /// Schedules the next re-read if [current] needs one ([_needsReread]) and
  /// neither a re-read nor a read is already pending.
  void _ensureRetry(RemoteSessionState current) {
    if (isClosed) return;
    if (!_needsReread(current)) {
      _cancelRetry();
      return;
    }
    if (_retryTimer != null || _retryHeldBack) return;
    if (_authorityRetryBackoff.isEmpty) return;
    final step = _retryAttempt < _authorityRetryBackoff.length
        ? _retryAttempt
        : _authorityRetryBackoff.length - 1;
    final delay = _authorityRetryBackoff[step];
    final cue = _cue;
    if (cue != null && !(current is RemoteSessionLive && current.isSuspended)) {
      _log(
        'the ${cue.kind} of ${cue.remoteSessionId} is re-read in '
        '${delay.inMilliseconds} ms',
      );
    }
    _retryTimer = _timerFactory(delay, () {
      _retryTimer = null;
      if (!isClosed) add(const _RemoteSessionAuthorityRetryDue());
    });
  }

  /// Whether [current] calls for re-reads of `/current`: a live session that
  /// is suspended, or a cue whose read has not reached the backend yet.
  bool _needsReread(RemoteSessionState current) =>
      (current is RemoteSessionLive && current.isSuspended) || _cueOutstanding;

  /// Whether [_cue] still calls for a read: it names a session that is not
  /// over, and no close of this device is on its way (that close settles the
  /// state with its own answer).
  bool get _cueOutstanding {
    final cue = _cue;
    return cue != null && !_isOver(cue.remoteSessionId) && !_confirmInFlight;
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _rereadDeferred = false;
  }

  /// Whether a read on the wire makes a re-read pointless right now: one that
  /// left in the current channel epoch and is still young — or so many reads
  /// on the wire that another one would only pile up behind them.
  bool get _retryHeldBack =>
      _readsOnTheWire.length >= _maxReadsOnTheWire ||
      _readsOnTheWire.values.any(
        (read) => read.young && read.epoch == _authorityEpoch,
      );

  /// A read stopped holding back the re-reads — it answered, or waited past
  /// [_authorityReadPatience]. A re-read it held back is made now; otherwise
  /// the next one is scheduled as usual.
  void _onReadReleased() {
    if (isClosed) return;
    final current = state;
    if (!_needsReread(current)) return;
    if (_rereadDeferred && !_retryHeldBack) {
      _rereadDeferred = false;
      add(const _RemoteSessionAuthorityRetryDue());
      return;
    }
    _ensureRetry(current);
  }

  /// What a read that started at [epoch] may say about the authority over
  /// [remoteSessionId]: confirmed only with the channel up since before the
  /// read left, and only for a session recorded as held first (see
  /// [_recordedHeld]).
  RemoteSessionAuthority _authorityFor(int epoch, String? remoteSessionId) =>
      _authorityChannelUp &&
          epoch == _authorityEpoch &&
          remoteSessionId != null &&
          _recordedHeld.contains(remoteSessionId)
      ? RemoteSessionAuthority.confirmed
      : RemoteSessionAuthority.suspended;

  // ----------------------------------------------------------------- syncing

  Future<void> _onSyncRequested(
    RemoteSessionSyncRequested event,
    Emitter<RemoteSessionState> emit,
  ) async {
    // A close already in flight will settle the state with the backend's own
    // answer; a sync racing it could only overwrite that with an older read.
    if (_confirmInFlight) return;
    await _syncAndReconcile(emit);
  }

  Future<void> _onAnnounced(
    RemoteSessionAnnounced event,
    Emitter<RemoteSessionState> emit,
  ) async {
    if (_confirmInFlight) return;

    final known = state;
    if (known is RemoteSessionLive &&
        known.session.id != event.remoteSessionId) {
      // Not a reason to distrust the answer that follows — the backend is asked
      // either way — but worth knowing: the local copy was already stale.
      _log('a session was announced other than the one held');
    }
    if (_cueAlreadyAsked(event.remoteSessionId)) return;
    _noteCue(event.remoteSessionId, 'creation');
    await _syncAndReconcile(emit);
  }

  /// `remote-session:active`: the only cue this bloc filters before reading.
  ///
  /// ```text
  /// it names the live session held      ──> read /current, and that decides
  /// the session held is already ACTIVE
  ///   and confirmed                     ──> ignored: nothing left to learn
  /// it names another session            ──> ignored: ownership never moves
  ///                                          because of a realtime payload
  /// it names a session ended here, or
  ///   one the backend said was closed   ──> ignored: an ended assistance is
  ///                                          not resumed by any event
  /// no session is held yet              ──> read /current
  /// ```
  ///
  /// The third line is the isolation rule. The last is not a hole in it:
  /// reading `/current` can only ever produce *this* device's session, because
  /// the backend answers it from the Device JWT and not from anything the event
  /// said.
  ///
  /// The second line is what keeps this from looping. The read this event
  /// triggers ends in `ACTIVE`, and a confirmed `ACTIVE` triggers no further
  /// read, so the chain is at most one call long.
  ///
  /// A read that fails does not lose the cue (Prompt 47): the session is
  /// re-read on the backoff until a read reaches the backend ([_cue]). Until
  /// then nothing changes — a confirmed CONNECTING stays CONNECTING, so no
  /// command runs — and the event itself never grants anything.
  Future<void> _onActivationAnnounced(
    RemoteSessionActivationAnnounced event,
    Emitter<RemoteSessionState> emit,
  ) async {
    if (_confirmInFlight) return;

    final known = state;
    if (known is RemoteSessionLive) {
      if (known.session.id != event.remoteSessionId) {
        _log(
          'an activation was announced for a session other than the one '
          'held: ignored',
        );
        return;
      }
      if (known is RemoteSessionActive && !known.isSuspended) {
        _log('an activation was announced for a session already ACTIVE');
        return;
      }
    }
    if (_endedHere.contains(event.remoteSessionId) ||
        _closedRemotely.containsKey(event.remoteSessionId)) {
      _log('an activation was announced for a session that is over: ignored');
      return;
    }
    if (_cueAlreadyAsked(event.remoteSessionId)) return;

    _log('activation of ${event.remoteSessionId} announced: reading /current');
    _noteCue(event.remoteSessionId, 'activation');
    await _syncAndReconcile(emit);
  }

  /// Records that a cue named [remoteSessionId] and must be followed by a read
  /// that reaches the backend. A repeat for the same session while it is still
  /// pending keeps the first one: its reads already count, and its budget is
  /// not extended.
  void _noteCue(String remoteSessionId, String kind) {
    final pending = _cue;
    if (pending != null && pending.remoteSessionId == remoteSessionId) return;
    _dropCue();
    // A cue with no re-read running starts the backoff from its first step.
    if (!_needsReread(state)) _retryAttempt = 0;
    final cue = _PendingCue(remoteSessionId, kind, afterRead: _readSequence);
    cue.budget = _timerFactory(_cueRetryBudget, () {
      if (!identical(_cue, cue)) return;
      _log(
        'the $kind of $remoteSessionId was not read within '
        '${_cueRetryBudget.inSeconds} s: no more re-reads for it (nothing '
        'granted; the next cue reads again)',
      );
      _dropCue();
      _onRereadReasonGone();
    });
    _cue = cue;
  }

  /// A repeat of the cue pending for [remoteSessionId] while a young read that
  /// left after it is on the wire: that read answers it, and the re-reads
  /// cover its failure. Nothing more is sent — duplicate events do not add
  /// reads.
  bool _cueAlreadyAsked(String remoteSessionId) {
    final cue = _cue;
    if (cue == null || cue.remoteSessionId != remoteSessionId) return false;
    final asked = _readsOnTheWire.entries.any(
      (read) =>
          read.key > cue.afterRead &&
          read.value.young &&
          read.value.epoch == _authorityEpoch,
    );
    if (asked) {
      _log(
        'the ${cue.kind} of $remoteSessionId was announced again: the read on '
        'its way answers it',
      );
    }
    return asked;
  }

  void _dropCue() {
    _cue?.budget?.cancel();
    _cue = null;
  }

  /// A reason for re-reading went away outside a state change (the cue's
  /// budget ran out): stop them unless another one remains.
  void _onRereadReasonGone() {
    if (isClosed || _needsReread(state)) return;
    _cancelRetry();
    _retryAttempt = 0;
  }

  /// `remote-session:closed`.
  ///
  /// For the session held, control is withdrawn before anything is awaited:
  /// the state leaves the live family on the spot, so the coordinators take
  /// down control, the peer connection, the signaling room and the screen
  /// capture in the same order FINALIZAR does. `CLOSED` is terminal at the
  /// backend, so acting on the event can only be early, never wrong — and a
  /// forged or stale one could at worst end an assistance, never grant one.
  ///
  /// The id is recorded whatever is held, for the same reason: a read already
  /// in flight that answers with that session live was overtaken by the close,
  /// and is mapped to closed.
  ///
  /// `/current` is read afterwards as with every other cue, and decides what
  /// comes next: normally nothing (Idle), possibly a new session.
  Future<void> _onClosureAnnounced(
    RemoteSessionClosureAnnounced event,
    Emitter<RemoteSessionState> emit,
  ) async {
    final id = event.remoteSessionId;
    _closedRemotely.putIfAbsent(id, () => event.endedBy);
    if (_cue?.remoteSessionId == id) _dropCue();

    final known = state;
    if (known is RemoteSessionLive) {
      if (known.session.id == id) {
        _authorityEpoch++;
        _lastClosure = event.endedBy;
        _log(
          'session $id closed by the backend (${event.endedBy.name}): '
          'control withdrawn',
        );
        emit(RemoteSessionClosedRemotely(id, endedBy: event.endedBy));
      } else {
        _log('a closure was announced for a session other than the one held');
      }
    }

    if (_confirmInFlight) return;
    await _syncAndReconcile(emit);
  }

  /// A read, and — when it shows the backend still holds live a session the
  /// user ended here with FINALIZAR — one more close of it.
  ///
  /// A session the tablet stopped because it lost authority gets no close,
  /// here or anywhere: the device does not take part in it any more, so the
  /// backend's grace runs out and it closes the session with `SYSTEM`. Until
  /// then the session simply stays ended here.
  ///
  /// This is the whole reconciliation of an unconfirmed end, and it is
  /// deliberately borrowed rather than scheduled: it runs on the cues that
  /// already cause a read (the socket coming back, the application starting,
  /// a realtime event, REINTENTAR), at most one close per cue, and only when
  /// the read itself reached the backend.
  Future<void> _syncAndReconcile(Emitter<RemoteSessionState> emit) async {
    final answered = await _sync(emit);
    if (!answered || _confirmInFlight) return;

    final current = state;
    if (current is RemoteSessionEndedLocally) {
      if (!_closeOwed(current.remoteSessionId)) {
        _log(
          'session ${current.remoteSessionId} stopped here '
          '(${current.reason.name}) is still live at the backend: waiting '
          'for its own close',
        );
        return;
      }
      _log(
        'session ${current.remoteSessionId} ended here is still live at '
        'the backend: closing it again',
      );
      await _confirm(emit, current.remoteSessionId);
    }
  }

  /// Reads `/current` and adopts whatever it says — except that a session
  /// ended on this tablet or closed by the backend is never adopted as live,
  /// and a live session is only *confirmed* when the read started after the
  /// realtime channel last came up and it is still up. Returns whether the
  /// backend answered.
  ///
  /// A known state never becomes *unknown* because the call failed. A live
  /// session stays live — a tablet that lost Wi-Fi must not tell the user the
  /// assistance is over — and a confirmed "no session" stays that way. A
  /// failed read never confirms anything either: a suspended session stays
  /// suspended and its grace period keeps running.
  Future<bool> _sync(
    Emitter<RemoteSessionState> emit, {
    Failure? reason,
  }) async {
    final generation = _generation;
    final known = state;
    if (known is RemoteSessionInitial || known is RemoteSessionUnavailable) {
      emit(const RemoteSessionLoading());
    }

    await _loadMarker();
    if (generation != _generation) return false;

    final epoch = _authorityEpoch;
    final sequence = ++_readSequence;
    final Result<RemoteSession?> result;
    final read = _ReadOnTheWire(epoch);
    _readsOnTheWire[sequence] = read;
    if (_cue case final cue? when _cueOutstanding) {
      _log(
        'read #$sequence left (the ${cue.kind} of ${cue.remoteSessionId} '
        'pending, ${_readsOnTheWire.length} on the wire)',
      );
    }
    read.patience = _timerFactory(_authorityReadPatience, () {
      read.young = false;
      if (_readsOnTheWire.containsKey(sequence)) {
        _log(
          'read #$sequence unanswered after '
          '${_authorityReadPatience.inSeconds} s: it no longer holds back the '
          're-reads (its answer still counts when it comes)',
        );
        _onReadReleased();
      }
    });
    try {
      result = await _loadCurrentRemoteSession();
    } finally {
      _readsOnTheWire.remove(sequence);
      read.patience?.cancel();
    }
    if (generation != _generation) return false;
    try {
      return await _adopt(emit, result, epoch, sequence, generation, reason);
    } finally {
      // Whatever the answer, a session still suspended gets its next re-read:
      // at once if one came due while this read held it back.
      _onReadReleased();
    }
  }

  Future<bool> _adopt(
    Emitter<RemoteSessionState> emit,
    Result<RemoteSession?> result,
    int epoch,
    int sequence,
    int generation,
    Failure? reason,
  ) async {
    switch (result) {
      case Ok<RemoteSession?>(:final value):
        _settleCue(sequence, value);
        return _adoptAnswer(emit, value, epoch, sequence, generation, reason);
      case Err<RemoteSession?>(:final failure):
        if (sequence < _newestAnsweredRead) {
          // A newer read has already reached the backend; this one failing
          // says nothing about what that one established.
          _log('a failed read overtaken by a newer answer: ignored');
          return false;
        }
        _weighCueFailure(sequence, failure);
        // Read *now*, not before the call: a FINALIZAR or a closure that
        // happened while this read was in flight has already moved the state,
        // and that is what stands.
        emit(switch (state) {
          RemoteSessionLive(:final session, :final authority) => _stateFor(
            session,
            lastFailure: reason,
            // Kept only if it is still confirmed: a failure never upgrades.
            authority:
                authority == RemoteSessionAuthority.confirmed &&
                    _authorityChannelUp
                ? RemoteSessionAuthority.confirmed
                : RemoteSessionAuthority.suspended,
          ),
          RemoteSessionEndedLocally(:final remoteSessionId) => _endedState(
            remoteSessionId,
            lastFailure: reason ?? failure,
          ),
          RemoteSessionClosedRemotely(:final remoteSessionId, :final endedBy) =>
            RemoteSessionClosedRemotely(
              remoteSessionId,
              endedBy: endedBy,
              lastFailure: reason ?? failure,
            ),
          // "There is no session" was established by the backend once; a
          // re-read that could not reach it does not un-establish it.
          RemoteSessionIdle(:final lastClosure) => RemoteSessionIdle(
            lastFailure: reason,
            lastClosure: lastClosure,
          ),
          _ => RemoteSessionUnavailable(reason ?? failure),
        });
        return false;
    }
  }

  /// Takes a successful `/current` answer into account — or does not.
  ///
  /// Reads overlap: a re-read of a suspended session may still be on the wire
  /// when the socket's return causes another, and a cue may race a retry. They
  /// answer in no particular order, and an answer is not newer because it
  /// arrived later. Before Prompt 41 every answer was applied as it came, and
  /// one that had left before the socket came back, answering after the read
  /// that confirmed the session, put it back to suspended: the signaling room
  /// was left, the web's recovery offer found nobody, and the screen capture
  /// ran out of receiver and had to be granted again (D1, seen on the T10A in
  /// S2 of the BACKEND Prompt 35 audit).
  ///
  /// So every read is numbered when it leaves ([_readSequence]), and an answer
  /// is weighed by what it can prove, not by when it arrived:
  ///
  /// ```text
  /// the answer is the session held, live      consistent: nothing changes,
  ///                                           least of all authority — only
  ///                                           the socket and a closure take
  ///                                           that away. The newest read may
  ///                                           refresh the session, never move
  ///                                           it back from ACTIVE to CONNECTING
  /// the answer is without the session held,
  ///   from a read that left after this
  ///   tablet knew the session                 proof it is over (CLOSED is
  ///                                           terminal): withdrawn, whatever
  ///                                           the order — even from a read
  ///                                           that was overtaken
  ///   from a read that may have been served
  ///   before the session existed              proves nothing either way: the
  ///                                           session is suspended (never
  ///                                           confirmed on that answer) and a
  ///                                           fresh read decides
  /// the answer is a session already over      ignored: never live again
  /// an overtaken read that would *grant*
  ///   anything — a session, a status          not applied; a fresh read is
  ///                                           made, and grants it if it holds
  /// the newest read, anything else            applied as always
  /// ```
  ///
  /// Granting is only ever done by the newest answer, and confirmation still
  /// needs the read to have started after the socket last came up
  /// ([_authorityFor]). Withdrawing is done by any answer that proves it.
  /// Returns whether the answer was applied.
  Future<bool> _adoptAnswer(
    Emitter<RemoteSessionState> emit,
    RemoteSession? value,
    int epoch,
    int sequence,
    int generation,
    Failure? reason,
  ) async {
    final answeredLive = value != null && _isLiveStatus(value.status)
        ? value
        : null;
    if (_startUnverified) {
      // The first answer since a start whose store could not be read. What it
      // shows live existed before this run, and nothing says whether that run
      // ended it: it is refused, never resumed.
      _startUnverified = false;
      if (answeredLive != null && !_isOver(answeredLive.id)) {
        _refuseAsNotResumable(answeredLive.id);
        _log(
          'session ${answeredLive.id} found live after a start whose '
          'ended-session store could not be read: not resumed',
        );
      }
    }
    if (answeredLive != null) {
      // Whatever becomes of this answer, the backend had this session when it
      // served it; any read that leaves from now on was served after that.
      _knownSince.putIfAbsent(answeredLive.id, () => _readSequence);
    }
    final overtaken = sequence < _newestAnsweredRead;
    if (!overtaken) _newestAnsweredRead = sequence;

    // What this answer proves is over: the session held, the one ended here
    // that the backend has not confirmed yet, and the one recorded as held.
    for (final id in {
      _heldSessionId(state),
      _pendingConfirmation,
      _heldInStore,
    }) {
      if (id == null || answeredLive?.id == id) continue;
      if (_isOverAtBackend(id) || !_answerProvesGone(id, sequence)) continue;
      _goneAtBackend.add(id);
      _log('session $id is no longer live at the backend (read #$sequence)');
    }
    final pending = _pendingConfirmation;
    if (pending != null &&
        answeredLive?.id != pending &&
        _isOverAtBackend(pending)) {
      _log('session $pending ended here is no longer live: confirmed');
      await _forgetPending(pending);
      if (generation != _generation) return false;
    }
    final held = _heldInStore;
    if (held != null && answeredLive?.id != held && _isOverAtBackend(held)) {
      await _forgetHeld(held);
      if (generation != _generation) return false;
    }

    // A live session this run has not recorded as held yet is recorded now,
    // and the write is waited for: only a recorded session can be confirmed
    // ([_authorityFor]). A failed write is tried again by the next read, and
    // until one succeeds the session stays suspended.
    if (answeredLive != null &&
        !overtaken &&
        !_isOver(answeredLive.id) &&
        !_recordedHeld.contains(answeredLive.id)) {
      await _recordHeld(answeredLive.id);
      if (generation != _generation) return false;
    }

    // Read now: the state may have moved while the marker was being cleared.
    final current = state;
    final heldId = _heldSessionId(current);

    if (answeredLive != null && _goneAtBackend.contains(answeredLive.id)) {
      _log(
        'read #$sequence answered ${answeredLive.id} live after it was seen '
        'over: ignored',
      );
      return false;
    }

    if (heldId != null &&
        answeredLive?.id != heldId &&
        !_isOverAtBackend(heldId)) {
      // Without the session held, from a read that may have been served
      // before the session existed. Not proof that it is over — and not a
      // reason to keep vouching for it either.
      _log(
        'read #$sequence answered without $heldId but may predate it: '
        'authority suspended until a fresh read decides',
      );
      if (current is RemoteSessionLive && !current.isSuspended) {
        emit(_withAuthority(current, RemoteSessionAuthority.suspended));
      }
      _requestFreshRead();
      return false;
    }

    if (current is RemoteSessionLive &&
        answeredLive != null &&
        answeredLive.id == heldId) {
      final heldRank = _statusRank(current.session.status);
      final answeredRank = _statusRank(answeredLive.status);
      if (overtaken) {
        if (answeredRank > heldRank) {
          // Newer than what is held, but from a read that cannot grant.
          _requestFreshRead();
        }
        _log('read #$sequence overtaken: it repeats $heldId, nothing changes');
        return false;
      }
      // A session never goes back from ACTIVE to CONNECTING at the backend;
      // an answer saying so was served before the one already applied.
      final session = answeredRank < heldRank ? current.session : answeredLive;
      // Confirmation is lost to the socket going down and to a closure, both
      // of which suspend at once. A read about the same session never takes
      // it away.
      final authority =
          current.authority == RemoteSessionAuthority.confirmed &&
              _authorityChannelUp
          ? RemoteSessionAuthority.confirmed
          : _authorityFor(epoch, session.id);
      _noteDeparture(session);
      emit(_stateFor(session, lastFailure: reason, authority: authority));
      return true;
    }

    if (overtaken) {
      if (heldId != null && _isOverAtBackend(heldId)) {
        // A withdrawal the answer proves; what it may say about another
        // session is left to a read that can grant it.
        _noteDeparture(null);
        emit(_stateFor(null, lastFailure: reason));
        if (answeredLive != null && !_isOver(answeredLive.id)) {
          _requestFreshRead();
        }
        return true;
      }
      if (answeredLive != null &&
          answeredLive.id != heldId &&
          !_isOver(answeredLive.id)) {
        _log('read #$sequence overtaken: it shows a session not held');
        _requestFreshRead();
      }
      return false;
    }

    _noteDeparture(value);
    emit(
      _stateFor(
        value,
        lastFailure: reason,
        authority: _authorityFor(epoch, value?.id),
      ),
    );
    return true;
  }

  /// A read numbered [sequence] reached the backend. If it left after the
  /// pending cue, the backend has now said what became of that session — in
  /// this answer, weighed by [_adoptAnswer] like any other — and the cue is
  /// settled. A read that left before the cue may predate what it announced,
  /// so it settles nothing.
  void _settleCue(int sequence, RemoteSession? answer) {
    final cue = _cue;
    if (cue == null || sequence <= cue.afterRead) return;
    _log(
      'read #$sequence answered the ${cue.kind} of ${cue.remoteSessionId}: '
      '${answer == null ? 'no session' : '${answer.id == cue.remoteSessionId ? 'that session' : 'another session'} ${answer.status.name}'}',
    );
    _dropCue();
  }

  /// A read numbered [sequence] failed. One that left after the pending cue
  /// either leaves it pending — the re-reads go on — or, when the backend (or
  /// something in front of it) refused the read rather than failed to serve
  /// it, drops it: asking again would be refused again.
  void _weighCueFailure(int sequence, Failure failure) {
    final cue = _cue;
    if (cue == null || sequence <= cue.afterRead || !_cueOutstanding) return;
    final status = failure is ServerFailure && failure.statusCode != null
        ? ' ${failure.statusCode}'
        : '';
    if (_worthRepeating(failure)) {
      _log(
        'read #$sequence for the ${cue.kind} of ${cue.remoteSessionId} '
        'failed (${failure.runtimeType}$status): it will be read again',
      );
      return;
    }
    _log(
      'read #$sequence for the ${cue.kind} of ${cue.remoteSessionId} was '
      'refused (${failure.runtimeType}$status): not repeated; the next cue '
      'reads again',
    );
    _dropCue();
  }

  /// Whether a failed `/current` read may go through if made again.
  ///
  /// ```text
  /// network (timeout, refused connection, no route)    yes
  /// 5xx, 408, 429, a body that could not be read       yes
  /// a 401 whose renewal could not reach the backend    yes (the renewal's
  ///                                                    own network / 5xx)
  /// 401 that survived a renewal                        no: the token was
  ///                                                    just renewed; another
  ///                                                    one changes nothing
  /// login 401 DEVICE_CREDENTIAL_REJECTED               no: the identity is
  ///                                                    being withdrawn (reset)
  /// 403                                                no: refused, not
  ///                                                    failed (outside the
  ///                                                    contract of /current;
  ///                                                    an inactive device, or
  ///                                                    something in front)
  /// 400, 404, 409, any other 4xx, a storage failure    no
  /// ```
  static bool _worthRepeating(Failure failure) => switch (failure) {
    NetworkFailure() => true,
    ServerFailure(:final statusCode) =>
      statusCode == null ||
          statusCode >= 500 ||
          statusCode == 408 ||
          statusCode == 429,
    _ => false,
  };

  /// Whether a read numbered [sequence] that answered without session [id]
  /// proves the session is over: it left after this tablet first saw [id]
  /// live. A session never seen live in this run (one recovered from the
  /// marker) existed before any read of this run left.
  bool _answerProvesGone(String id, int sequence) =>
      sequence > (_knownSince[id] ?? 0);

  /// Over at the backend for good: closed by an event, or proven by a read or
  /// by this device's confirmed close.
  bool _isOverAtBackend(String id) =>
      _goneAtBackend.contains(id) || _closedRemotely.containsKey(id);

  /// Over for this tablet, at the backend or here.
  bool _isOver(String id) => _isOverAtBackend(id) || _endedHere.contains(id);

  /// The session the state is about, live or not.
  static String? _heldSessionId(RemoteSessionState state) => switch (state) {
    RemoteSessionLive(:final session) => session.id,
    RemoteSessionEndedLocally(:final remoteSessionId) => remoteSessionId,
    RemoteSessionClosedRemotely(:final remoteSessionId) => remoteSessionId,
    _ => null,
  };

  /// One more read, made now, to settle what an answer could not. It leaves
  /// after everything known so far, so its own answer is never "may predate
  /// it" about the session held: this cannot chain.
  void _requestFreshRead() {
    if (isClosed) return;
    add(const RemoteSessionSyncRequested());
  }

  static int _statusRank(RemoteSessionStatus status) => switch (status) {
    RemoteSessionStatus.connecting => 1,
    RemoteSessionStatus.active => 2,
    RemoteSessionStatus.closed => 3,
    RemoteSessionStatus.unknown => 0,
  };

  /// Keeps [_lastClosure] in step with a successful read: the session the
  /// tablet was taking part in is gone without FINALIZAR here, or a new one has
  /// begun.
  void _noteDeparture(RemoteSession? live) {
    final previous = state;
    final heldId = switch (previous) {
      RemoteSessionLive(:final session) => session.id,
      RemoteSessionClosedRemotely(:final remoteSessionId) => remoteSessionId,
      _ => null,
    };
    if (heldId != null && (live == null || live.id != heldId)) {
      final closedBy = _closedRemotely[heldId];
      final wasSuspended =
          previous is RemoteSessionLive && previous.isSuspended;
      if (closedBy == null && wasSuspended) {
        // Found gone by a read made while the tablet could not confirm it, and
        // nobody said who closed it: it went during a connection problem.
        // Most likely the backend's SYSTEM close; possibly the technician.
        _lastClosure = null;
        _interrupted = true;
      } else {
        _lastClosure = closedBy ?? RemoteSessionEndedBy.unknown;
        _interrupted = false;
      }
    }
    if (live != null &&
        _isLiveStatus(live.status) &&
        !_endedHere.contains(live.id) &&
        !_closedRemotely.containsKey(live.id)) {
      _lastClosure = null;
      _interrupted = false;
    }
  }

  // ----------------------------------------------------------------- closing

  Future<void> _onCloseRequested(
    RemoteSessionCloseRequested event,
    Emitter<RemoteSessionState> emit,
  ) async {
    switch (state) {
      case RemoteSessionLive(:final session):
        await _endHere(emit, session.id);
      case RemoteSessionEndedLocally(:final remoteSessionId)
          when !_confirmInFlight:
        if (!_closeOwed(remoteSessionId)) {
          // Stopped here because authority was lost: there is no close to
          // send (it would read as the user's FINALIZAR). Asking again is all
          // there is to do.
          await _syncAndReconcile(emit);
          return;
        }
        // REINTENTAR: the assistance is already over here; this only tells the
        // backend again.
        await _confirm(emit, remoteSessionId);
      default:
        // Nothing to close, or a close already under way. This is the whole
        // double-tap protection: the state leaves the live family before
        // anything is awaited, so a second press finds nothing to end.
        return;
    }
  }

  /// Ends the assistance on this tablet, then tells the backend.
  ///
  /// Everything that withdraws the technician's access happens in the first,
  /// synchronous part: the session joins [_endedHere] and the state becomes
  /// [RemoteSessionEndedLocally]. Every coordinator reads that as "no
  /// assistance", so the control channel stops obeying, a remote touch is let
  /// go, the peer connection closes and the screen capture stops — none of it
  /// waiting for the network, and none of it undone by what the network says.
  ///
  /// The id comes from the state, which was built from an authenticated
  /// response — never from the widget that raised the event, and never from a
  /// realtime payload.
  Future<void> _endHere(
    Emitter<RemoteSessionState> emit,
    String remoteSessionId, {
    RemoteSessionLocalEndReason reason =
        RemoteSessionLocalEndReason.userRequest,
  }) async {
    final generation = _generation;
    // Only the user's own FINALIZAR is reported to the backend: that call is
    // recorded as `endedBy: DEVICE`, and an end the user did not ask for must
    // not read like one. See [_onAuthorityGraceExpired].
    final closeOwed = reason == RemoteSessionLocalEndReason.userRequest;
    // Whatever a cue announced, the user (or the grace) has just ended the
    // assistance: nothing is pursued on its behalf any more.
    _dropCue();
    _endedHere.add(remoteSessionId);
    _endReasons[remoteSessionId] = reason;
    _lastClosure = null;
    _interrupted = !closeOwed;
    final token = closeOwed ? _confirming = Object() : null;
    emit(_endedState(remoteSessionId));
    _log('assistance ended on this tablet for $remoteSessionId');

    // Remembered before the backend is told, so that an application killed
    // while the close is in flight still refuses this session when it starts
    // again. The marker never gates the end itself: a store that cannot be
    // written costs the restart guarantee, not the local revocation.
    await _loadMarker();
    await _rememberPending(remoteSessionId, closeOwed: closeOwed);
    if (generation != _generation) {
      if (token != null && identical(_confirming, token)) _confirming = null;
      return;
    }
    if (token == null) return;

    await _confirm(emit, remoteSessionId, token: token);
  }

  /// Sends the close for a session already ended here, and records what the
  /// backend made of it. Never moves the session back to live.
  Future<void> _confirm(
    Emitter<RemoteSessionState> emit,
    String remoteSessionId, {
    Object? token,
  }) async {
    final generation = _generation;
    final confirming = _confirming = token ?? Object();
    emit(_endedState(remoteSessionId));

    void done() {
      if (identical(_confirming, confirming)) _confirming = null;
    }

    try {
      final result = await _closeRemoteSession(remoteSessionId);
      if (generation != _generation) return;

      switch (result) {
        case Ok<RemoteSession>(:final value)
            when value.confirmsCloseOf(remoteSessionId):
          // `200` with this very session `CLOSED`: confirmed. The close is
          // idempotent, so this is the answer to the first close, to a repeat
          // after a lost response, and to a close the technician or the backend
          // made first — `endedBy` says which, and any of them is a
          // confirmation. The screen can leave the assistance at once...
          _log(
            'close of $remoteSessionId confirmed by the backend '
            '(endedBy ${value.endedBy?.name ?? 'absent'})',
          );
          // Proof it is over, like a read that comes back without it: a read
          // still on the wire that answers it live was served before this.
          _goneAtBackend.add(remoteSessionId);
          await _forgetPending(remoteSessionId);
          if (generation != _generation) return;
          await _forgetHeld(remoteSessionId);
          if (generation != _generation) return;
          done();
          emit(_stateFor(value));
          // ...and the contract's own recovery call agrees. Normally `null`.
          await _sync(emit);
        case Ok<RemoteSession>(:final value):
          // `200` that does not say this session is closed: another id, a
          // status other than `CLOSED`, or no `endedAt`. Not the documented
          // answer, so not a confirmation — and never a reason to adopt what it
          // carries: the session stays ended here, its marker stays, and
          // `/current` decides, exactly as after a `404`. One read, no second
          // close: the next cue reconciles it, as after any other failure.
          _log(
            'close of $remoteSessionId answered 200 without confirming it '
            '(same id: ${value.id == remoteSessionId}, '
            'status: ${value.status.name}, '
            'endedAt: ${value.endedAt == null ? 'absent' : 'present'}): '
            'asking /current',
          );
          done();
          await _sync(emit, reason: const ServerFailure());
        case Err<RemoteSession>(:final failure) when _meansStaleState(failure):
          // `404`: no session of this device has that id — what this client
          // believed is not what the backend holds.
          // `409`: the session is still live but its request cannot complete;
          // nothing was written.
          // An already-`CLOSED` session of this device is neither: it answers
          // `200` (above). Nothing is guessed here either; the backend is
          // asked, and whatever it answers this session stays ended here.
          done();
          await _sync(emit, reason: failure);
        case Err<RemoteSession>(:final failure):
          // Network, 5xx, 401, 400: nothing is known to have happened at the
          // backend. The assistance is still over on this tablet — that was
          // never the backend's to decide — and only the confirmation is
          // pending.
          _log(
            'close of $remoteSessionId not confirmed by the backend: '
            '${failure.runtimeType}',
          );
          done();
          emit(_endedState(remoteSessionId, lastFailure: failure));
      }
    } finally {
      done();
    }
  }

  // ------------------------------------------------------------------- reset

  Future<void> _onResetRequested(
    RemoteSessionResetRequested event,
    Emitter<RemoteSessionState> emit,
  ) async {
    _generation++;
    _authorityEpoch++;
    _dropCue();
    _confirming = null;
    _lastClosure = null;
    _interrupted = false;
    // [_endedHere], [_closedRemotely] and the stored marker are deliberately
    // kept. A session that is over does not become acceptable because the
    // identity was reset.
    emit(const RemoteSessionInitial());
  }

  @override
  Future<void> close() {
    _cancelGrace();
    _cancelRetry();
    _dropCue();
    return super.close();
  }

  // ---------------------------------------------------------------- marker

  Future<void> _loadMarker() => _markerLoaded ??= _readMarker();

  /// Reads what an earlier run left: the session it ended (the marker) and
  /// the session it took part in (the held record). Each read is tried twice.
  /// If either cannot be read, the start is unverified ([_startUnverified]):
  /// nothing found live by this run's first answer is resumed.
  Future<void> _readMarker() async {
    final marker = await _readStore(_endedSessionStore.read, 'marker');
    if (marker == null) {
      _startUnverified = true;
    } else if (marker.$1 case final ended?) {
      final remoteSessionId = ended.remoteSessionId;
      _endedHere.add(remoteSessionId);
      if (!ended.closeOwed) {
        _endReasons.putIfAbsent(
          remoteSessionId,
          () => RemoteSessionLocalEndReason.authorityLost,
        );
      }
      _pendingConfirmation ??= remoteSessionId;
      _log(
        'session $remoteSessionId was ended on this tablet before: '
        'it will not be resumed',
      );
    }

    final held = await _readStore(_endedSessionStore.readHeld, 'held record');
    if (held == null) {
      _startUnverified = true;
    } else if (held.$1 case final heldId?) {
      _heldInStore = heldId;
      // Ended by the earlier run and recorded: the marker says how. Taken
      // part in and not recorded as ended: that run crashed, or its FINALIZAR
      // could not be written. The two cannot be told apart here.
      if (!_endedHere.contains(heldId)) _refuseAsNotResumable(heldId);
      _log(
        'session $heldId was taken part in by an earlier run: it will not be '
        'resumed',
      );
    }
    if (_startUnverified) {
      _log(
        'the ended-session store could not be read: a session found live now '
        'will not be resumed',
      );
    }
  }

  /// [read], and once more if it fails: a record of its value, or `null` if
  /// neither attempt could read the store.
  Future<(T,)?> _readStore<T>(Future<T> Function() read, String what) async {
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        return (await read(),);
      } on EndedRemoteSessionStoreException {
        _log('the ended-session $what could not be read (attempt $attempt)');
      }
    }
    return null;
  }

  /// [remoteSessionId] is refused as live from now on, as a session ended
  /// here that owes no close.
  void _refuseAsNotResumable(String remoteSessionId) {
    _endedHere.add(remoteSessionId);
    _endReasons.putIfAbsent(
      remoteSessionId,
      () => RemoteSessionLocalEndReason.notResumable,
    );
  }

  /// Records [remoteSessionId] as held before it can be confirmed. Tried
  /// twice; if both fail it is not recorded, and cannot be confirmed in this
  /// run until a later read records it.
  Future<void> _recordHeld(String remoteSessionId) async {
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        await _endedSessionStore.writeHeld(remoteSessionId);
        _recordedHeld.add(remoteSessionId);
        _heldInStore = remoteSessionId;
        return;
      } on EndedRemoteSessionStoreException {
        _log(
          'session $remoteSessionId could not be recorded as held '
          '(attempt $attempt)',
        );
      }
    }
    _log(
      'session $remoteSessionId is not recorded as held: its authority will '
      'not be confirmed',
    );
  }

  Future<void> _forgetHeld(String remoteSessionId) async {
    if (_heldInStore != remoteSessionId) return;
    _heldInStore = null;
    try {
      await _endedSessionStore.clearHeld();
    } on EndedRemoteSessionStoreException {
      // Harmless: it names a session the backend no longer holds live, which
      // a next start refuses for nothing.
      _log('the held-session record could not be cleared');
    }
  }

  /// Writes the marker, tried twice. A failure costs only how the backend
  /// hears about the end after a restart (a close owed becomes the backend's
  /// own SYSTEM close): the session was recorded as held before it could be
  /// controlled, and a next start refuses it for that alone.
  Future<void> _rememberPending(
    String remoteSessionId, {
    required bool closeOwed,
  }) async {
    _pendingConfirmation = remoteSessionId;
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        await _endedSessionStore.write(
          EndedRemoteSessionMarker(remoteSessionId, closeOwed: closeOwed),
        );
        return;
      } on EndedRemoteSessionStoreException {
        _log(
          'the ended-session marker could not be written (attempt $attempt)',
        );
      }
    }
    _log(
      'session $remoteSessionId: marker not written; a next start refuses it '
      'all the same, as taken part in by an earlier run',
    );
  }

  Future<void> _forgetPending(String remoteSessionId) async {
    if (_pendingConfirmation != remoteSessionId) return;
    _pendingConfirmation = null;
    try {
      await _endedSessionStore.clear();
    } on EndedRemoteSessionStoreException {
      // Harmless: a stale marker only names a session the backend no longer
      // holds live, and the next read that shows that clears it again.
      _log('the ended-session marker could not be cleared');
    }
  }

  // ---------------------------------------------------------------- plumbing

  bool get _confirmInFlight => _confirming != null;

  /// Whether a session ended here is one the backend must be told about with
  /// `POST close` (FINALIZAR), as opposed to one the backend closes itself.
  bool _closeOwed(String remoteSessionId) =>
      switch (_endReasons[remoteSessionId]) {
        null || RemoteSessionLocalEndReason.userRequest => true,
        RemoteSessionLocalEndReason.authorityLost ||
        RemoteSessionLocalEndReason.notResumable => false,
      };

  /// `404` and `409` both mean the same thing here: what this client believed
  /// is not what the backend holds, and the close did not happen. The contract
  /// is explicit that the client re-reads state rather than interpreting the
  /// message. Neither stands for "already closed" any more: that is a `200`.
  static bool _meansStaleState(Failure failure) =>
      failure is ConflictFailure || failure is NotFoundFailure;

  static bool _isLiveStatus(RemoteSessionStatus status) =>
      status == RemoteSessionStatus.connecting ||
      status == RemoteSessionStatus.active;

  RemoteSessionEndedLocally _endedState(
    String remoteSessionId, {
    Failure? lastFailure,
  }) => RemoteSessionEndedLocally(
    remoteSessionId,
    confirming: _confirmInFlight,
    lastFailure: lastFailure,
    reason:
        _endReasons[remoteSessionId] ?? RemoteSessionLocalEndReason.userRequest,
  );

  RemoteSessionLive _withAuthority(
    RemoteSessionLive live,
    RemoteSessionAuthority authority,
  ) => switch (live) {
    RemoteSessionConnecting(:final session, :final lastFailure) =>
      RemoteSessionConnecting(
        session,
        authority: authority,
        lastFailure: lastFailure,
      ),
    RemoteSessionActive(:final session, :final lastFailure) =>
      RemoteSessionActive(
        session,
        authority: authority,
        lastFailure: lastFailure,
      ),
  };

  /// The single mapping from a backend payload to a screen state.
  ///
  /// [authority] defaults to suspended: only a caller that has established a
  /// fresh read with the channel up may say otherwise.
  RemoteSessionState _stateFor(
    RemoteSession? session, {
    Failure? lastFailure,
    RemoteSessionAuthority authority = RemoteSessionAuthority.suspended,
  }) {
    if (session == null) {
      return RemoteSessionIdle(
        lastFailure: lastFailure,
        lastClosure: _lastClosure,
        interrupted: _lastClosure == null && _interrupted,
      );
    }

    // The places a backend answer is overruled, and only in one direction: a
    // session that is over here is reported as over, never as live.
    if (_isLiveStatus(session.status)) {
      if (_endedHere.contains(session.id)) {
        return _endedState(session.id, lastFailure: lastFailure);
      }
      final endedBy = _closedRemotely[session.id];
      if (endedBy != null) {
        return RemoteSessionClosedRemotely(
          session.id,
          endedBy: endedBy,
          lastFailure: lastFailure,
        );
      }
    }

    return switch (session.status) {
      RemoteSessionStatus.connecting => RemoteSessionConnecting(
        session,
        authority: authority,
        lastFailure: lastFailure,
      ),
      RemoteSessionStatus.active => RemoteSessionActive(
        session,
        authority: authority,
        lastFailure: lastFailure,
      ),
      // `CLOSED` is terminal and `/current` never returns it; it reaches here
      // only as the answer to this device's own close. `unknown` lands here
      // too — a status this build cannot interpret must not be rendered as if
      // it were one it can, and above all must not claim that a technician is
      // connected.
      RemoteSessionStatus.closed || RemoteSessionStatus.unknown =>
        RemoteSessionIdle(lastFailure: lastFailure),
    };
  }

  void _log(String message) {
    if (kDebugMode) developer.log(message, name: _loggerName);
  }
}

/// A `/current` read on the wire: the channel epoch it left in, and whether it
/// is still young enough to hold back the re-reads (see
/// [RemoteSessionBloc.defaultAuthorityReadPatience]).
final class _ReadOnTheWire {
  _ReadOnTheWire(this.epoch);

  final int epoch;
  bool young = true;
  Timer? patience;
}

/// A session a realtime cue named, waiting for a read that reaches the
/// backend (see [RemoteSessionBloc._cue]).
final class _PendingCue {
  _PendingCue(this.remoteSessionId, this.kind, {required this.afterRead});

  /// As the event named it. Only ever *compared* with what reads return and
  /// with the sessions known to be over: it is never adopted, closed or
  /// joined because a cue named it.
  final String remoteSessionId;

  /// `creation` or `activation`, for the log.
  final String kind;

  /// The number of the last read that left before the cue. Only a read
  /// numbered above it was served after the backend announced the change.
  final int afterRead;

  /// Ends the re-reads [RemoteSessionBloc.defaultCueRetryBudget] after the
  /// cue.
  Timer? budget;
}
