/// What Android says about its default network.
///
/// A **hint**, never evidence. Neither a network that is available nor one
/// that Android validated proves that the backend can be reached, and neither
/// says anything about who this device is or whether a remote session is still
/// live. The realtime channel uses [available] and [validated] for one thing
/// only: to start a connection attempt now instead of at the end of the
/// transport's reconnection backoff. The handshake that attempt makes, and the
/// REST read that follows it, decide everything exactly as before.
enum NetworkAvailabilityChange {
  /// A default network appeared: Wi-Fi associated and configured, or another
  /// network took over.
  available,

  /// The default network passed Android's own connectivity check.
  validated,

  /// There is no default network any more.
  lost;

  /// Whether this is a reason to try connecting again.
  bool get mayReconnect => this != lost;
}

/// Port to the platform's view of the default network.
///
/// Event-driven: implementations register for changes while listened to and
/// never poll. A platform that cannot tell simply never emits, which leaves
/// the transport's own reconnection backoff in charge, as it always was.
abstract interface class NetworkAvailabilityMonitor {
  /// Broadcast. Changes that happen while nobody listens are not replayed.
  Stream<NetworkAvailabilityChange> get changes;
}

/// The monitor of a platform that cannot tell: nothing ever happens.
final class SilentNetworkAvailabilityMonitor
    implements NetworkAvailabilityMonitor {
  const SilentNetworkAvailabilityMonitor();

  @override
  Stream<NetworkAvailabilityChange> get changes =>
      const Stream<NetworkAvailabilityChange>.empty();
}
