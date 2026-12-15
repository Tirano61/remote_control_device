import 'package:equatable/equatable.dart';

/// Which candidate pairs a peer connection may use.
enum WebRtcIceTransportPolicy {
  /// Direct paths first, a relay when there is no other. What the backend
  /// sends today.
  all,

  /// Only through a TURN relay.
  relay,
}

/// One ICE server entry: URLs that share the same credentials, if any.
///
/// [username] and [credential] are the temporary TURN credentials the backend
/// issues for one end of one remote session. They are secrets: they live in
/// memory only, they are never written to storage, sent through signaling or
/// logged, and [toString] leaves them out — and the hosts with them.
class WebRtcIceServer extends Equatable {
  const WebRtcIceServer(this.urls, {this.username, this.credential});

  final List<String> urls;
  final String? username;
  final String? credential;

  @override
  List<Object?> get props => [urls, username, credential];

  @override
  String toString() =>
      'WebRtcIceServer(${urls.length} url(s)'
      '${credential == null ? '' : ', credentials: <redacted>'})';
}

/// The ICE servers and the transport policy a peer connection is built with.
///
/// They come from `GET /device/remote-sessions/:id/ice-config`, once per peer
/// connection; see `IceConfigurationSource`. Nothing here is authority: a
/// relay that can be reached says nothing about whether the screen may be
/// transmitted or a command obeyed.
class WebRtcIceConfiguration extends Equatable {
  const WebRtcIceConfiguration(
    this.iceServers, {
    this.transportPolicy = WebRtcIceTransportPolicy.all,
  });

  /// No ICE servers: host candidates only.
  const WebRtcIceConfiguration.none()
    : iceServers = const [],
      transportPolicy = WebRtcIceTransportPolicy.all;

  /// Reads the single STUN URL of the `WEBRTC_STUN_URL` define, treating an
  /// empty or blank value as "not configured" — `String.fromEnvironment`
  /// yields `''` when the define is absent, and an empty `urls` entry would be
  /// a malformed server rather than no server.
  ///
  /// A development aid, and nothing more: it only counts when the backend
  /// answered that it has no ICE server at all (`AppConfig.webRtcStunUrl`).
  factory WebRtcIceConfiguration.fromStunUrl(String? stunUrl) {
    final url = stunUrl?.trim() ?? '';
    if (url.isEmpty) return const WebRtcIceConfiguration.none();
    return WebRtcIceConfiguration([
      WebRtcIceServer([url]),
    ]);
  }

  final List<WebRtcIceServer> iceServers;
  final WebRtcIceTransportPolicy transportPolicy;

  /// What this configuration offers, without a host, a username or a
  /// credential: the only form of it that may reach a log.
  String get summary {
    final urls = [for (final server in iceServers) ...server.urls];
    final turn = urls.where(_isTurn).toList();
    if (urls.isEmpty) return 'no ICE servers, policy ${transportPolicy.name}';
    final relays = turn.isEmpty
        ? ''
        : ' (${{for (final url in turn) _transportOf(url)}.join(', ')})';
    return '${urls.length - turn.length} STUN, ${turn.length} TURN$relays, '
        'policy ${transportPolicy.name}';
  }

  static bool _isTurn(String url) =>
      url.startsWith('turn:') || url.startsWith('turns:');

  static String _transportOf(String url) {
    if (url.startsWith('turns:')) return 'tls';
    return url.endsWith('?transport=tcp') ? 'tcp' : 'udp';
  }

  @override
  List<Object?> get props => [iceServers, transportPolicy];

  @override
  String toString() => 'WebRtcIceConfiguration($summary)';
}
