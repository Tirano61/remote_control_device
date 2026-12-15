import 'package:equatable/equatable.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';

/// Where a negotiation gets the ICE configuration of its peer connection.
///
/// It answers one question — *which servers* — and never another. Whether the
/// offer may be answered, the screen transmitted or a command obeyed is decided
/// elsewhere, before and after this, and no outcome here changes it.
abstract interface class IceConfigurationSource {
  /// The configuration for a peer connection about to be built in
  /// [remoteSessionId]. Never throws, and always answers within a bounded time.
  ///
  /// Two calls for the same session while one is being answered share it.
  Future<IceConfigurationOutcome> obtain(String remoteSessionId);

  /// Nobody waits for the request on its way any more: it is cancelled, and
  /// answered with [IceConfigurationAbandoned].
  void abandon();

  /// Forgets every configuration that is not of [remoteSessionId], and
  /// abandons a request for any other; `null` for all of them. Called when the
  /// live session changes, so that no credential outlives its session.
  void keepOnly(String? remoteSessionId);
}

/// What a negotiation gets. Only [IceConfigurationReady] allows building a peer
/// connection: the others are never a reason to build one without its servers.
sealed class IceConfigurationOutcome extends Equatable {
  const IceConfigurationOutcome();

  @override
  List<Object?> get props => const [];
}

final class IceConfigurationReady extends IceConfigurationOutcome {
  const IceConfigurationReady(this.configuration);

  final WebRtcIceConfiguration configuration;

  @override
  List<Object?> get props => [configuration];
}

/// The backend said no.
final class IceConfigurationDenied extends IceConfigurationOutcome {
  const IceConfigurationDenied(this.refusal);

  final IceConfigurationRefusal refusal;

  @override
  List<Object?> get props => [refusal];
}

/// The backend could not be asked, or did not answer with a configuration, in
/// the time a negotiation can wait.
final class IceConfigurationNotObtained extends IceConfigurationOutcome {
  const IceConfigurationNotObtained();
}

/// The negotiation it was for is gone.
final class IceConfigurationAbandoned extends IceConfigurationOutcome {
  const IceConfigurationAbandoned();
}
