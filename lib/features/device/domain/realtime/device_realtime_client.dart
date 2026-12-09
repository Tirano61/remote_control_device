import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';

/// Port to the realtime channel of the backend (`/devices`).
///
/// The Socket.IO package lives behind this interface and nowhere else, so
/// domain and presentation never import `package:socket_io_client`.
abstract interface class DeviceRealtimeClient {
  /// Everything the connection has to say. Broadcast: late subscribers are
  /// allowed, and a signal emitted with no listener is simply dropped.
  Stream<DeviceRealtimeSignal> get signals;

  /// Opens a connection authenticated with [deviceToken].
  ///
  /// Any previous connection is released first, so a token that has been
  /// replaced can never survive inside a cached transport object.
  void connect(String deviceToken);

  /// Where the current connection stands right now, as far as the transport
  /// can tell. Read, never acted on here: the realtime bloc uses it to decide
  /// whether a network that came back is worth an attempt of its own.
  RealtimeTransportPhase get transportPhase;

  /// Closes and releases the current connection. Intentional: no reconnection
  /// follows, and no [RealtimeDisconnected] signal is emitted for it.
  void disconnect();

  /// Releases the connection and closes [signals]. The client is unusable
  /// afterwards.
  Future<void> dispose();
}

/// What the transport of the current connection is doing.
enum RealtimeTransportPhase {
  /// There is no connection: none was opened, or it was released.
  none,

  /// The namespace accepted the connection.
  connected,

  /// An attempt is on its way: the transport is connecting, or connected and
  /// waiting for the namespace to answer the handshake. Interrupting it could
  /// only throw away an attempt that may be about to succeed.
  attempting,

  /// Nothing is on its way: the transport is waiting out its reconnection
  /// backoff, or the connection was destroyed and only the client can open
  /// another one.
  waiting,
}
