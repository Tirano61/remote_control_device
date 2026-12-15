import 'package:equatable/equatable.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';

/// An ICE configuration as the backend issued it for one remote session.
class IssuedIceConfiguration extends Equatable {
  const IssuedIceConfiguration({
    required this.remoteSessionId,
    required this.configuration,
    this.ttl,
    this.expiresAt,
  });

  /// The session it was issued for. It is not valid for any other.
  final String remoteSessionId;

  final WebRtcIceConfiguration configuration;

  /// How long the TURN credentials stay valid, counted from when they were
  /// issued. `null` when there are none: then nothing in it expires.
  ///
  /// This, and never [expiresAt], is what validity is computed from: the
  /// tablet's clock may be wrong.
  final Duration? ttl;

  /// The same instant by the server's clock. Informative.
  final DateTime? expiresAt;

  @override
  List<Object?> get props => [remoteSessionId, configuration, ttl, expiresAt];

  @override
  String toString() =>
      'IssuedIceConfiguration($remoteSessionId, ${configuration.summary}, '
      'ttl: ${ttl?.inSeconds} s)';
}
