import 'dart:async';

/// Tells whoever cares that `POST /device-auth/login` succeeded **and** its
/// Device JWT was installed as the session token — at startup, or as a
/// renewal by the realtime channel or by any authenticated REST call.
///
/// The counterpart of `DeviceCredentialRevocation`, and just as narrow: the
/// fact is the whole message. It carries no token, no device id and no
/// credential, and it authorises nothing — it is a hint for secondary work
/// (diagnostics publish after every login, as their contract asks). A login
/// whose token was not installed (authorisation was withdrawn while it was on
/// the wire) is not reported.
class DeviceLoginEvents {
  final StreamController<void> _controller = StreamController<void>.broadcast();

  /// Broadcast. A report with no listener is dropped.
  Stream<void> get logins => _controller.stream;

  void report() {
    if (_controller.isClosed) return;
    _controller.add(null);
  }

  Future<void> dispose() async {
    if (!_controller.isClosed) await _controller.close();
  }
}
