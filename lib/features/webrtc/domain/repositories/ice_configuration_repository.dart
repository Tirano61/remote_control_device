import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';

/// Asks the backend for the ICE configuration of a remote session.
abstract interface class IceConfigurationRepository {
  /// One request, with the Device JWT and its usual single renewal. Never
  /// throws, and never retries anything else.
  ///
  /// [abandoned] completes when nobody is waiting for the answer any more: the
  /// request is then cancelled, and nothing further is sent for it.
  Future<IceConfigurationAnswer> request(
    String remoteSessionId, {
    required Future<void> abandoned,
  });
}
