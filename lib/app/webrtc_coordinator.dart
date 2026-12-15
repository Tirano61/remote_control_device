import 'dart:async';

import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';
import 'package:remote_control_device/features/signaling/domain/entities/remote_signaling_message.dart';
import 'package:remote_control_device/features/signaling/presentation/bloc/signaling/signaling_bloc.dart';
import 'package:remote_control_device/features/webrtc/presentation/bloc/webrtc_session/webrtc_session_bloc.dart';

/// Feeds the WebRTC layer the things it cannot see for itself.
///
/// ```text
/// SignalingBloc.incoming   webrtc:offer          ──> the one trigger
///                          webrtc:ice-candidate  ──> applied or queued
///
/// SignalingBloc.state      joined session id     ──> may this device relay?
///
/// RemoteSessionBloc.state  live session id       ──> does the assistance exist?
///                          active + confirmed id ──> may a command be obeyed?
/// ```
///
/// And one thing goes the other way:
///
/// ```text
/// WebRtcSessionBloc.sessionDoubts   the backend refused an ICE configuration
///                                   for the live session (404, 409…)
///                                     ──> RemoteSessionBloc reads /current
/// ```
///
/// The refusal is not taken as the truth about the session. It is a reason to
/// ask, and the read that follows decides, as after any other notice.
///
/// Only the first of those starts anything. The rest are preconditions, and the
/// disappearance of a joined or live session is what ends a negotiation — never
/// their arrival.
///
/// `webrtc:answer` is deliberately not forwarded. This device is the answerer
/// and creates every answer itself; one arriving from the peer would mean the
/// web had answered an offer this device never made, so it is dropped where it
/// is parsed rather than given to a peer connection.
///
/// As with every other coordinator here, neither bloc learns the other exists.
/// `SignalingBloc` knows nothing about peer connections, `RemoteSessionBloc`
/// knows nothing about either, and `WebRtcSessionBloc` sees three ports and no
/// blocs at all.
class WebRtcCoordinator {
  WebRtcCoordinator({
    required SignalingBloc signalingBloc,
    required RemoteSessionBloc remoteSessionBloc,
    required WebRtcSessionBloc webRtcBloc,
  }) : _signalingBloc = signalingBloc,
       _remoteSessionBloc = remoteSessionBloc,
       _webRtcBloc = webRtcBloc;

  final SignalingBloc _signalingBloc;
  final RemoteSessionBloc _remoteSessionBloc;
  final WebRtcSessionBloc _webRtcBloc;

  StreamSubscription<RemoteSignalingMessage>? _incomingSubscription;
  StreamSubscription<SignalingState>? _signalingSubscription;
  StreamSubscription<RemoteSessionState>? _remoteSessionSubscription;
  StreamSubscription<String>? _doubtSubscription;

  void start() {
    // The current values count, not only future transitions: on a restart the
    // socket may already be joined and the session already recovered by the
    // time this is wired, and an offer arriving then must find both known.
    _webRtcBloc.add(
      WebRtcSignalingAvailabilityChanged(_joinedIdOf(_signalingBloc.state)),
    );
    _forwardRemoteSession(_remoteSessionBloc.state);

    _incomingSubscription = _signalingBloc.incoming.listen(_onSignalingMessage);
    _signalingSubscription = _signalingBloc.stream.listen(
      (state) => _webRtcBloc.add(
        WebRtcSignalingAvailabilityChanged(_joinedIdOf(state)),
      ),
    );
    _remoteSessionSubscription = _remoteSessionBloc.stream.listen(
      _forwardRemoteSession,
    );
    _doubtSubscription = _webRtcBloc.sessionDoubts.listen(_onSessionDoubt);
  }

  /// Only while that session is the live one: anything else has been settled
  /// already.
  void _onSessionDoubt(String remoteSessionId) {
    if (_liveIdOf(_remoteSessionBloc.state) != remoteSessionId) return;
    _remoteSessionBloc.add(const RemoteSessionSyncRequested());
  }

  /// Authorisation first, then existence. When the user ends the assistance
  /// both become `null` at once, and the order is the order the tablet lets go:
  /// commands stop being obeyed and a remote touch is released before the peer
  /// connection and the screen capture are taken down.
  ///
  /// Confirmed authority sits between the two: it is narrower than "live" and
  /// wider than "may obey", and it is what a recovery offer is checked against.
  void _forwardRemoteSession(RemoteSessionState state) {
    _webRtcBloc.add(WebRtcActiveRemoteSessionChanged(_activeIdOf(state)));
    _webRtcBloc.add(WebRtcRemoteSessionAuthorityChanged(_confirmedIdOf(state)));
    _webRtcBloc.add(
      WebRtcRemoteSessionChanged(
        _liveIdOf(state),
        endedRemoteSessionId: _endedIdOf(state),
      ),
    );
  }

  void _onSignalingMessage(RemoteSignalingMessage message) {
    switch (message) {
      case OfferReceived(:final offer):
        _webRtcBloc.add(WebRtcOfferReceived(offer));
      case IceCandidateReceived(:final candidate):
        _webRtcBloc.add(WebRtcRemoteIceReceived(candidate));
      case AnswerReceived():
        // Nothing answers this device: it is the answerer. An answer arriving
        // here would be the web replying to an offer that was never made, so
        // it is ignored rather than applied.
        return;
    }
  }

  /// The session this device may relay for, or `null`. Only [SignalingJoined]
  /// qualifies — joining, failed and idle all mean the same thing to a peer
  /// connection: nothing can be sent.
  static String? _joinedIdOf(SignalingState state) => switch (state) {
    SignalingJoined(:final remoteSessionId) => remoteSessionId,
    _ => null,
  };

  /// The live session, or `null`. `RemoteSessionLive` is exactly the backend's
  /// `CONNECTING`/`ACTIVE` that the user has not ended; everything else — no
  /// session, one that could not be read, a cleared identity, an assistance the
  /// user ended here whatever the backend still says — is "no assistance",
  /// which is the safe reading.
  static String? _liveIdOf(RemoteSessionState state) => switch (state) {
    RemoteSessionLive(:final session) => session.id,
    _ => null,
  };

  /// The session that is over for this tablet, or `null`: ended here
  /// (FINALIZAR, or the grace period ran out) or closed by the backend. Both
  /// are terminal; nothing makes either live again.
  static String? _endedIdOf(RemoteSessionState state) => switch (state) {
    RemoteSessionEndedLocally(:final remoteSessionId) => remoteSessionId,
    RemoteSessionClosedRemotely(:final remoteSessionId) => remoteSessionId,
    _ => null,
  };

  /// The session a control command may run in, or `null`: `ACTIVE`, and
  /// *confirmed*. A user who pressed FINALIZAR ASISTENCIA has withdrawn their
  /// consent from that moment: the state is then [RemoteSessionEndedLocally],
  /// never `ACTIVE` again for that session. A session the backend closed is
  /// [RemoteSessionClosedRemotely]. And an `ACTIVE` session whose
  /// authorisation the tablet cannot currently confirm — the realtime channel
  /// is down, or back but not reconciled — is suspended: still live, so the
  /// peer and the screen survive a short outage, but obeying nothing.
  static String? _activeIdOf(RemoteSessionState state) => switch (state) {
    RemoteSessionActive(
      :final session,
      authority: RemoteSessionAuthority.confirmed,
    ) =>
      session.id,
    _ => null,
  };

  /// The live session the tablet can vouch for right now, `CONNECTING` or
  /// `ACTIVE`, or `null`. Suspended authority, an ended session or none at all
  /// all read the same: no peer connection may be replaced.
  static String? _confirmedIdOf(RemoteSessionState state) => switch (state) {
    RemoteSessionLive(
      :final session,
      authority: RemoteSessionAuthority.confirmed,
    ) =>
      session.id,
    _ => null,
  };

  Future<void> dispose() async {
    await _incomingSubscription?.cancel();
    await _signalingSubscription?.cancel();
    await _remoteSessionSubscription?.cancel();
    await _doubtSubscription?.cancel();
    _incomingSubscription = null;
    _signalingSubscription = null;
    _remoteSessionSubscription = null;
    _doubtSubscription = null;
  }
}
