/// Single source of truth for environment-dependent configuration.
///
/// The backend base URL is injected at compile time so that development and
/// production builds differ only by a `--dart-define`, without introducing a
/// flavor system this early in the project:
///
/// ```text
/// flutter run   --dart-define=BACKEND_BASE_URL=http://192.168.1.50:3000
/// flutter build apk --dart-define=BACKEND_BASE_URL=https://api.example.com
/// ```
///
/// The default value points at `10.0.2.2`, which is how the Android emulator
/// reaches `localhost` on the host machine running `remote_control_backend`.
class AppConfig {
  const AppConfig({
    required this.backendBaseUrl,
    this.webRtcStunUrl = '',
    this.connectTimeout = const Duration(seconds: 10),
    this.sendTimeout = const Duration(seconds: 15),
    this.receiveTimeout = const Duration(seconds: 15),
    this.realtimeConnectTimeout = const Duration(seconds: 10),
    this.realtimeReconnectionDelay = const Duration(seconds: 2),
    this.realtimeReconnectionDelayMax = const Duration(seconds: 20),
    this.realtimeReauthRetryDelay = const Duration(seconds: 15),
    this.realtimeRecoveryBackoff = const [
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(seconds: 60),
    ],
    this.realtimeStableConnectionPeriod = const Duration(seconds: 30),
    this.realtimeHeartbeatTolerance = const Duration(seconds: 3),
    this.signalingAckTimeout = const Duration(seconds: 10),
  });

  /// Builds the configuration from the compile-time environment.
  factory AppConfig.fromEnvironment() => const AppConfig(
    backendBaseUrl: _backendBaseUrlFromEnvironment,
    webRtcStunUrl: _webRtcStunUrlFromEnvironment,
  );

  static const String defaultBackendBaseUrl = 'http://10.0.2.2:3000';

  static const String _backendBaseUrlFromEnvironment = String.fromEnvironment(
    'BACKEND_BASE_URL',
    defaultValue: defaultBackendBaseUrl,
  );

  /// Empty unless the define is given, which is what "no ICE servers" is
  /// spelled as here. `String.fromEnvironment` cannot be null.
  static const String _webRtcStunUrlFromEnvironment = String.fromEnvironment(
    'WEBRTC_STUN_URL',
  );

  /// Socket.IO namespace this client is allowed to use, per `REALTIME.md`.
  /// `/technicians` belongs to `remote_control_web` and is never opened here.
  static const String deviceRealtimeNamespace = '/devices';

  /// Root of the `remote_control_backend` HTTP server.
  ///
  /// The backend registers no global prefix, so routes hang directly off this
  /// URL (`<baseUrl>/device-auth/login`).
  final String backendBaseUrl;

  /// A STUN server for development, used **only when the backend answers that
  /// it has no ICE server at all**. Injected under the same name as in
  /// `remote_control_web`:
  ///
  /// ```text
  /// flutter run --dart-define=WEBRTC_STUN_URL=stun:stun.l.google.com:19302
  /// ```
  ///
  /// Empty by default. The servers of a real deployment, TURN included, come
  /// from `GET /device/remote-sessions/:id/ice-config` for each session
  /// (`ICE_STUN_URLS` and `ICE_TURN_URLS` in the backend), and a single one of
  /// them there is enough for this define to be ignored: a value compiled into
  /// an APK never competes with, or is added to, the backend's. It is not a
  /// fallback for a request that failed either.
  ///
  /// It stays because the console still reads its own from the same define, and
  /// a build made with it has to keep working against a backend with nothing
  /// configured. It can only be STUN: a TURN credential compiled into an APK is
  /// not a credential. See `docs/ICE_TURN_INTEGRATION.md`.
  final String webRtcStunUrl;

  final Duration connectTimeout;
  final Duration sendTimeout;
  final Duration receiveTimeout;

  /// How long a single Socket.IO connection attempt may take before it is
  /// treated as failed.
  final Duration realtimeConnectTimeout;

  /// Delay before the first reconnection attempt. Each further attempt doubles
  /// it, up to [realtimeReconnectionDelayMax]. Kept in the seconds range on
  /// purpose: a tablet with no network must not hammer the radio.
  final Duration realtimeReconnectionDelay;

  final Duration realtimeReconnectionDelayMax;

  /// Delay before retrying a Device JWT renewal that could not be completed
  /// because the backend was unreachable.
  final Duration realtimeReauthRetryDelay;

  /// Delays before each further attempt to re-open a socket the transport
  /// cannot recover by itself (a refused handshake, a server-initiated
  /// disconnection), after the first one, which runs at once. The last step
  /// repeats for as long as it takes; only a confirmed refusal of the
  /// credential stops the attempts.
  final List<Duration> realtimeRecoveryBackoff;

  /// How long a connection must stay up before the next recovery is allowed
  /// to run at once again. Bounds a backend that keeps accepting and dropping
  /// the socket to one login per backoff step.
  final Duration realtimeStableConnectionPeriod;

  /// How long past the announced `pingInterval` an Engine.IO `PING` may be
  /// late before the connection's heartbeat counts as overdue and the remote
  /// session's authority is suspended (13 s with the backend's 10 s). The
  /// interval itself is never configured here: it comes from the handshake.
  /// See `HeartbeatWatchdog`.
  final Duration realtimeHeartbeatTolerance;

  /// How long to wait for a signaling ACK before treating it as unanswered.
  ///
  /// `REALTIME.md` guarantees that every signaling handler answers its ACK,
  /// including on rejection, so a silence is never the backend deciding not to
  /// reply — it is the connection having died between the emit and the answer.
  /// The timeout exists so that a join awaiting a reply that can no longer come
  /// does not stall the signaling state machine for the rest of the session.
  final Duration signalingAckTimeout;

  /// URL of the `/devices` namespace, in the form `socket_io_client` expects.
  ///
  /// That package derives the namespace from the *path* of the URL it is given,
  /// so the namespace is appended to the same base URL the HTTP client uses
  /// rather than configured separately. This is the only place the two are
  /// joined; the realtime infrastructure never builds a URL of its own.
  ///
  /// It follows that the base URL must be the server root — which it is, since
  /// the backend registers no global prefix. A base URL carrying a path would
  /// make `socket_io_client` read that path as part of the namespace.
  String get deviceRealtimeUrl =>
      '${backendBaseUrl.replaceAll(RegExp(r'/+$'), '')}'
      '$deviceRealtimeNamespace';
}
