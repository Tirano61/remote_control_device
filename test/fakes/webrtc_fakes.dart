import 'dart:async';
import 'dart:convert';

import 'package:remote_control_device/features/remote_control/data/remote_control_channel_codec.dart';
import 'package:remote_control_device/features/remote_control/domain/entities/remote_control_ack.dart';
import 'package:remote_control_device/features/remote_control/domain/entities/remote_control_inbound_message.dart';
import 'package:remote_control_device/features/signaling/domain/entities/signaling_relay_result.dart';
import 'package:remote_control_device/features/signaling/domain/entities/webrtc_answer.dart';
import 'package:remote_control_device/features/signaling/domain/entities/webrtc_ice_candidate.dart';
import 'package:remote_control_device/features/signaling/domain/entities/webrtc_offer.dart';
import 'package:remote_control_device/features/screen_capture/domain/entities/screen_video_track.dart';
import 'package:remote_control_device/features/webrtc/domain/control_channel.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/peer_ice_candidate.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/screen_video_attachment.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_connection_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_data_channel_message.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_data_channel_state.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_session_description.dart';
import 'package:remote_control_device/features/webrtc/domain/ice_configuration_source.dart';
import 'package:remote_control_device/features/webrtc/domain/webrtc_peer_client.dart';
import 'package:remote_control_device/features/webrtc/domain/webrtc_signaling_gateway.dart';

import 'remote_session_fakes.dart';
import 'signaling_fakes.dart';

/// Stand-ins for everything on the far side of the WebRTC port.
///
/// WebRTC on Android is a native library: a unit test cannot start one, cannot
/// gather a real candidate and cannot connect two peers. That is exactly why
/// the port exists — the negotiation, the queues, the generations and the
/// channel rules are ordinary Dart and are tested here, while the real
/// `flutter_webrtc` adapter is verified where it can only be verified, with a
/// browser and a tablet.

/// A second SDP, so a genuinely new offer can never be mistaken for a repeat
/// of the one being negotiated.
const String testSecondOfferSdp = 'v=0\r\no=- 77777 2 IN IP4 127.0.0.1\r\n';

/// The answer this fake stack produces. Different from every offer fixture, so
/// a test that relayed the wrong SDP shows it.
const String testLocalAnswerSdp = 'v=0\r\no=- 11111 2 IN IP4 127.0.0.1\r\n';

WebRtcOffer offerFor({
  String remoteSessionId = testRemoteSessionId,
  String sdp = testSdp,
}) => WebRtcOffer(remoteSessionId: remoteSessionId, sdp: sdp);

WebRtcIceCandidate remoteCandidate({
  String remoteSessionId = testRemoteSessionId,
  String candidate = testIceCandidate,
  String? sdpMid = '0',
  int? sdpMLineIndex = 0,
}) => WebRtcIceCandidate(
  remoteSessionId: remoteSessionId,
  candidate: candidate,
  sdpMid: sdpMid,
  sdpMLineIndex: sdpMLineIndex,
);

PeerIceCandidate localCandidate(String line) =>
    PeerIceCandidate(candidate: line, sdpMid: '0', sdpMLineIndex: 0);

/// Hands out [FakeWebRtcPeerConnection]s and remembers every one of them, so a
/// test can assert that a second negotiation built a second connection — or
/// that a duplicate offer built none.
class FakeWebRtcPeerConnectionFactory implements WebRtcPeerConnectionFactory {
  final List<FakeWebRtcPeerConnection> created = [];

  /// The configurations each connection was asked for, in order.
  final List<WebRtcIceConfiguration> configurations = [];

  /// When true, the next [create] throws — a peer connection that could not be
  /// built at all.
  bool failNextCreate = false;

  /// When true, every connection handed out refuses the offer it is given. The
  /// flag lives here because the connection is created inside the negotiation,
  /// where a test has no chance to reach it first.
  bool failSetRemoteDescription = false;

  /// What every connection handed out answers when asked to attach the screen.
  /// Here for the same reason: the attach happens inside the negotiation.
  ScreenVideoAttachment screenVideoAttachment = ScreenVideoAttachment.attached;

  /// When set, [create] does not answer until the test completes it. The only
  /// way to observe what happens to an offer arriving mid-construction.
  Completer<void>? createGate;

  /// Applied to every connection handed out: `setRemoteDescription` does not
  /// return until the test completes it. Set here rather than on a connection
  /// because the connection is created inside the negotiation, which is over
  /// by the time a test could reach it.
  Completer<void>? setRemoteDescriptionGate;

  FakeWebRtcPeerConnection get last => created.last;
  int get createCount => created.length;

  @override
  Future<WebRtcPeerConnection> create(
    WebRtcIceConfiguration configuration,
  ) async {
    configurations.add(configuration);
    await createGate?.future;
    if (failNextCreate) {
      failNextCreate = false;
      throw StateError('peer connection could not be created');
    }
    final connection = FakeWebRtcPeerConnection()
      ..failSetRemoteDescription = failSetRemoteDescription
      ..setRemoteDescriptionGate = setRemoteDescriptionGate
      ..screenVideoAttachment = screenVideoAttachment;
    created.add(connection);
    return connection;
  }
}

/// Records the negotiation in the order it happened and lets the test push
/// everything a real connection would report.
class FakeWebRtcPeerConnection implements WebRtcPeerConnection {
  /// Every call, in order, as a short name. This is what the offer-flow test
  /// asserts on: the order of `setRemoteDescription`, `createAnswer` and
  /// `setLocalDescription` is the negotiation, and getting it wrong produces a
  /// connection that never pairs.
  final List<String> calls = [];

  final List<WebRtcSessionDescription> remoteDescriptions = [];
  final List<WebRtcSessionDescription> localDescriptions = [];

  /// Remote candidates actually handed to the connection, in order.
  final List<PeerIceCandidate> addedRemoteCandidates = [];

  /// Screen tracks this connection was asked to attach, in order. Its length
  /// is how "exactly one m=video" is asserted without touching an SDP: a
  /// second attach would be a second transceiver.
  final List<ScreenVideoTrack> attachedScreenTracks = [];

  /// What [attachScreenVideo] answers. `noVideoTransceiver` is an offer with
  /// no video section; `failed` is a transceiver that refused the track.
  ScreenVideoAttachment screenVideoAttachment = ScreenVideoAttachment.attached;

  /// What [createAnswer] produces.
  WebRtcSessionDescription answer = const WebRtcSessionDescription.answer(
    testLocalAnswerSdp,
  );

  /// When true, [setRemoteDescription] throws.
  bool failSetRemoteDescription = false;

  /// When set, [setRemoteDescription] does not answer until completed, so a
  /// test can deliver ICE while the offer is still being applied.
  Completer<void>? setRemoteDescriptionGate;

  int closeCount = 0;
  bool get isClosed => closeCount > 0;

  final StreamController<WebRtcConnectionState> _connectionStates =
      StreamController<WebRtcConnectionState>.broadcast();
  final StreamController<PeerIceCandidate> _localIceCandidates =
      StreamController<PeerIceCandidate>.broadcast();
  final StreamController<WebRtcDataChannel> _dataChannels =
      StreamController<WebRtcDataChannel>.broadcast();

  @override
  Stream<WebRtcConnectionState> get connectionStates =>
      _connectionStates.stream;

  @override
  Stream<PeerIceCandidate> get localIceCandidates => _localIceCandidates.stream;

  @override
  Stream<WebRtcDataChannel> get dataChannels => _dataChannels.stream;

  @override
  Future<void> setRemoteDescription(
    WebRtcSessionDescription description,
  ) async {
    calls.add('setRemoteDescription');
    remoteDescriptions.add(description);
    await setRemoteDescriptionGate?.future;
    if (failSetRemoteDescription) throw StateError('bad offer');
  }

  @override
  Future<ScreenVideoAttachment> attachScreenVideo(
    ScreenVideoTrack track,
  ) async {
    calls.add('attachScreenVideo');
    attachedScreenTracks.add(track);
    return screenVideoAttachment;
  }

  @override
  Future<WebRtcSessionDescription> createAnswer() async {
    calls.add('createAnswer');
    return answer;
  }

  @override
  Future<void> setLocalDescription(WebRtcSessionDescription description) async {
    calls.add('setLocalDescription');
    localDescriptions.add(description);
  }

  /// When set, [addRemoteIceCandidate] does not answer until completed: a
  /// candidate still being applied when the connection is replaced.
  Completer<void>? addRemoteIceCandidateGate;

  @override
  Future<void> addRemoteIceCandidate(PeerIceCandidate candidate) async {
    calls.add('addRemoteIceCandidate');
    addedRemoteCandidates.add(candidate);
    await addRemoteIceCandidateGate?.future;
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (!_connectionStates.isClosed) await _connectionStates.close();
    if (!_localIceCandidates.isClosed) await _localIceCandidates.close();
    if (!_dataChannels.isClosed) await _dataChannels.close();
  }

  // ----------------------------------------------------------------- pushes

  /// Reports a connection state, as libwebrtc would.
  void pushConnectionState(WebRtcConnectionState state) {
    if (_connectionStates.isClosed) return;
    _connectionStates.add(state);
  }

  /// Reports a locally gathered candidate.
  void pushLocalCandidate(PeerIceCandidate candidate) {
    if (_localIceCandidates.isClosed) return;
    _localIceCandidates.add(candidate);
  }

  /// Reports a data channel opened by the peer.
  FakeWebRtcDataChannel pushDataChannel({
    String label = controlDataChannelLabel,
    WebRtcDataChannelState state = WebRtcDataChannelState.connecting,
  }) {
    final channel = FakeWebRtcDataChannel(label: label, initialState: state);
    if (!_dataChannels.isClosed) _dataChannels.add(channel);
    return channel;
  }
}

class FakeWebRtcDataChannel implements WebRtcDataChannel {
  FakeWebRtcDataChannel({
    required this.label,
    WebRtcDataChannelState initialState = WebRtcDataChannelState.connecting,
  }) : _state = initialState;

  @override
  final String label;

  @override
  bool get ordered => true;

  WebRtcDataChannelState _state;
  int closeCount = 0;
  bool get isClosed => closeCount > 0;

  /// Every ack the bloc asked this channel to send. Recorded whatever the
  /// channel's state, so a late ack shows up here instead of being hidden by
  /// the real adapter's own refusal.
  final List<RemoteControlAck> sentAcks = [];

  final StreamController<WebRtcDataChannelState> _states =
      StreamController<WebRtcDataChannelState>.broadcast();
  final StreamController<RemoteControlInboundMessage> _controlMessages =
      StreamController<RemoteControlInboundMessage>.broadcast();

  @override
  WebRtcDataChannelState get state => _state;

  @override
  Stream<WebRtcDataChannelState> get states => _states.stream;

  @override
  Stream<RemoteControlInboundMessage> get controlMessages =>
      _controlMessages.stream;

  @override
  Future<void> sendControlAck(RemoteControlAck ack) async => sentAcks.add(ack);

  @override
  Future<void> close() async {
    closeCount++;
    _state = WebRtcDataChannelState.closed;
    if (!_states.isClosed) await _states.close();
    if (!_controlMessages.isClosed) await _controlMessages.close();
  }

  void pushState(WebRtcDataChannelState state) {
    _state = state;
    if (!_states.isClosed) _states.add(state);
  }

  /// A frame arriving, through the same decoder the real adapter uses.
  void pushFrame(WebRtcDataChannelMessage frame) {
    if (_controlMessages.isClosed) return;
    final decoded = RemoteControlChannelCodec.decode(frame);
    if (decoded != null) _controlMessages.add(decoded);
  }

  /// A well-formed tap arriving as a text frame.
  void pushTap(String id, {double x = 0.5, double y = 0.5}) => pushFrame(
    WebRtcDataChannelMessage.text(
      '{"v":1,"type":"tap","id":"$id","x":$x,"y":$y}',
    ),
  );

  /// A well-formed long press arriving as a text frame.
  void pushLongPress(String id, {double x = 0.5, double y = 0.5}) => pushFrame(
    WebRtcDataChannelMessage.text(
      '{"v":1,"type":"long_press","id":"$id","x":$x,"y":$y}',
    ),
  );

  /// A well-formed swipe arriving as a text frame.
  void pushSwipe(
    String id, {
    double startX = 0.5,
    double startY = 0.8,
    double endX = 0.5,
    double endY = 0.2,
    int durationMs = 300,
  }) => pushFrame(
    WebRtcDataChannelMessage.text(
      '{"v":1,"type":"swipe","id":"$id",'
      '"startX":$startX,"startY":$startY,"endX":$endX,"endY":$endY,'
      '"durationMs":$durationMs}',
    ),
  );

  /// A well-formed back arriving as a text frame.
  void pushBack(String id) => pushFrame(
    WebRtcDataChannelMessage.text('{"v":1,"type":"back","id":"$id"}'),
  );

  /// A well-formed home arriving as a text frame.
  void pushHome(String id) => pushFrame(
    WebRtcDataChannelMessage.text('{"v":1,"type":"home","id":"$id"}'),
  );

  /// A well-formed recents arriving as a text frame.
  void pushRecents(String id) => pushFrame(
    WebRtcDataChannelMessage.text('{"v":1,"type":"recents","id":"$id"}'),
  );

  /// A well-formed set_text arriving as a text frame.
  void pushSetText(String id, String text) => pushFrame(
    WebRtcDataChannelMessage.text(
      jsonEncode({'v': 1, 'type': 'set_text', 'id': id, 'text': text}),
    ),
  );

  /// A well-formed ime_enter arriving as a text frame.
  void pushImeEnter(String id) => pushFrame(
    WebRtcDataChannelMessage.text('{"v":1,"type":"ime_enter","id":"$id"}'),
  );
}

/// Answers every negotiation with [outcome] — no ICE servers unless a test
/// says otherwise — and records who asked and what was given up.
class FakeIceConfigurationSource implements IceConfigurationSource {
  FakeIceConfigurationSource([
    this.outcome = const IceConfigurationReady(WebRtcIceConfiguration.none()),
  ]);

  IceConfigurationOutcome outcome;

  /// When set, [obtain] does not answer until the test completes it: the
  /// request is on the wire.
  Completer<void>? gate;

  /// The session of every request, in order.
  final List<String> requested = [];

  /// Every session [keepOnly] was told to keep, in order.
  final List<String?> kept = [];

  int abandonCount = 0;

  @override
  Future<IceConfigurationOutcome> obtain(String remoteSessionId) async {
    requested.add(remoteSessionId);
    final answer = outcome;
    await gate?.future;
    return answer;
  }

  @override
  void abandon() => abandonCount++;

  @override
  void keepOnly(String? remoteSessionId) => kept.add(remoteSessionId);
}

/// The signaling half, recording exactly what would go on the wire.
class FakeWebRtcSignalingGateway implements WebRtcSignalingGateway {
  final List<WebRtcAnswer> sentAnswers = [];
  final List<WebRtcIceCandidate> sentIceCandidates = [];

  /// What every answer relay returns. A `SignalingRelayDelivered('')` means
  /// "delivered", with the id filled in from the request.
  SignalingRelayResult answerResult = const SignalingRelayDelivered('');

  /// What every candidate relay returns.
  SignalingRelayResult candidateResult = const SignalingRelayDelivered('');

  /// When set, [sendAnswer] does not answer until the test completes it, so a
  /// test can gather local candidates while the answer is still in flight.
  Completer<void>? answerGate;

  @override
  Future<SignalingRelayResult> sendAnswer(WebRtcAnswer answer) async {
    sentAnswers.add(answer);
    await answerGate?.future;
    return _resultFor(answerResult, answer.remoteSessionId);
  }

  @override
  Future<SignalingRelayResult> sendIceCandidate(
    WebRtcIceCandidate candidate,
  ) async {
    sentIceCandidates.add(candidate);
    return _resultFor(candidateResult, candidate.remoteSessionId);
  }

  /// The candidate lines that were relayed, in order — which is the whole
  /// point of the ICE ordering tests.
  List<String> get sentIceLines => [
    for (final candidate in sentIceCandidates) candidate.candidate,
  ];

  static SignalingRelayResult _resultFor(
    SignalingRelayResult scripted,
    String remoteSessionId,
  ) => scripted is SignalingRelayDelivered && scripted.remoteSessionId.isEmpty
      ? SignalingRelayDelivered(remoteSessionId)
      : scripted;
}
