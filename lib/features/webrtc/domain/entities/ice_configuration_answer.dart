import 'package:equatable/equatable.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/issued_ice_configuration.dart';

/// How one request for an ICE configuration ended.
///
/// The categories are the reactions they call for, not HTTP statuses: the
/// statuses stay in the data layer.
sealed class IceConfigurationAnswer extends Equatable {
  const IceConfigurationAnswer();

  @override
  List<Object?> get props => const [];
}

/// `200`, and everything in it matches the contract.
final class IceConfigurationIssued extends IceConfigurationAnswer {
  const IceConfigurationIssued(this.issued);

  final IssuedIceConfiguration issued;

  @override
  List<Object?> get props => [issued];
}

/// The backend answered and said no. Asking again changes nothing, and it is
/// never a reason to connect without its configuration.
final class IceConfigurationRefused extends IceConfigurationAnswer {
  const IceConfigurationRefused(this.reason);

  final IceConfigurationRefusal reason;

  @override
  List<Object?> get props => [reason];
}

enum IceConfigurationRefusal {
  /// `401` that survived a renewal of the Device JWT.
  unauthorized,

  /// The permanent credential was refused while renewing. Already reported to
  /// the device session, which withdraws the authorisation.
  credentialRejected,

  /// `403`. Outside the contract of this endpoint.
  forbidden,

  /// `404`: no such session for this device. It may not exist, or belong to
  /// another one.
  notFound,

  /// `409`: this device's session is CLOSED.
  sessionClosed,

  /// `400` or any other `4xx`.
  rejected;

  /// Whether it contradicts what this tablet believes about the session, so
  /// `/device/remote-sessions/current` has to be read. The other two say
  /// nothing about the session: that read would be refused just the same.
  bool get contradictsSession => switch (this) {
    unauthorized || credentialRejected => false,
    forbidden || notFound || sessionClosed || rejected => true,
  };
}

/// Nothing was learnt: no network, a timeout, a `5xx`, a `429`, or something
/// in front of the backend answering for it. Worth asking again, for a while.
final class IceConfigurationUnavailable extends IceConfigurationAnswer {
  const IceConfigurationUnavailable({this.retryAfter});

  /// The wait the backend asked for (`429 ICE_CONFIG_RATE_LIMITED`).
  final Duration? retryAfter;

  @override
  List<Object?> get props => [retryAfter];
}

/// `200`, but not the documented response. None of it is used.
final class IceConfigurationMalformed extends IceConfigurationAnswer {
  const IceConfigurationMalformed();
}

/// The device authorisation the request started under is gone — or there was
/// none. Whatever was answered is discarded.
final class IceConfigurationWithdrawn extends IceConfigurationAnswer {
  const IceConfigurationWithdrawn();
}
