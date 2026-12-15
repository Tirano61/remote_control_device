import 'dart:async';

import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/issued_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/repositories/ice_configuration_repository.dart';

import 'remote_session_fakes.dart';

/// The ICE configuration of `docs/backend/ENDPOINTS.md`. Every value is
/// fictitious: the hosts are reserved names and no secret signed anything.
const String testStunUrl = 'stun:turn.example.net:3478';
const String testTurnUdp = 'turn:turn.example.net:3478?transport=udp';
const String testTurnTcp = 'turn:turn.example.net:3478?transport=tcp';
const String testTurnTls = 'turns:turn.example.net:443?transport=tcp';
const String testTurnUsername = '1797345600:device-$testRemoteSessionId';
const String testTurnCredential = 'Bem6JkDIklb7VHVg55zY5TCkcag=';

/// A `200` body. TURN is there exactly when [turn] names URLs, and the validity
/// with it, as the contract says.
Map<String, Object?> iceResponse({
  bool stun = false,
  String stunUrl = testStunUrl,
  List<String> turn = const [],
  int ttlSeconds = 3600,
}) => {
  'iceServers': [
    if (stun)
      {
        'urls': [stunUrl],
      },
    if (turn.isNotEmpty)
      {
        'urls': turn,
        'username': testTurnUsername,
        'credential': testTurnCredential,
      },
  ],
  'iceTransportPolicy': 'all',
  'expiresAt': turn.isEmpty ? null : '2026-12-15T15:00:00.000Z',
  'ttlSeconds': turn.isEmpty ? null : ttlSeconds,
};

const Map<String, Object?> iceRateLimitedBody = {
  'statusCode': 429,
  'code': 'ICE_CONFIG_RATE_LIMITED',
  'message': 'Too many ICE configuration requests',
  'error': 'Too Many Requests',
  'retryAfterSeconds': 2,
};

/// A configuration told apart by [credential], so a test can see which of two
/// answers a peer connection was built with.
WebRtcIceConfiguration turnConfiguration([
  String credential = testTurnCredential,
]) => WebRtcIceConfiguration([
  const WebRtcIceServer([testStunUrl]),
  WebRtcIceServer(
    const [testTurnUdp, testTurnTcp],
    username: testTurnUsername,
    credential: credential,
  ),
]);

IceConfigurationIssued issuedTurn({
  String credential = testTurnCredential,
  Duration ttl = const Duration(hours: 1),
  String remoteSessionId = testRemoteSessionId,
}) => IceConfigurationIssued(
  IssuedIceConfiguration(
    remoteSessionId: remoteSessionId,
    configuration: turnConfiguration(credential),
    ttl: ttl,
  ),
);

IceConfigurationIssued issuedWithoutServers({
  String remoteSessionId = testRemoteSessionId,
}) => IceConfigurationIssued(
  IssuedIceConfiguration(
    remoteSessionId: remoteSessionId,
    configuration: const WebRtcIceConfiguration.none(),
  ),
);

/// Replays [answers], the last one for good, and records every request.
class FakeIceConfigurationRepository implements IceConfigurationRepository {
  FakeIceConfigurationRepository(this.answers);

  List<IceConfigurationAnswer> answers;
  final List<FakeIceRequest> requests = [];

  /// While true, requests stay on the wire until the test answers them.
  bool hold = false;

  @override
  Future<IceConfigurationAnswer> request(
    String remoteSessionId, {
    required Future<void> abandoned,
  }) {
    final request = FakeIceRequest(remoteSessionId);
    requests.add(request);
    unawaited(abandoned.then((_) => request.isAbandoned = true));
    if (!hold) {
      request.answer(answers.length > 1 ? answers.removeAt(0) : answers.single);
    }
    return request._answer.future;
  }
}

class FakeIceRequest {
  FakeIceRequest(this.remoteSessionId);

  final String remoteSessionId;
  final Completer<IceConfigurationAnswer> _answer =
      Completer<IceConfigurationAnswer>();

  /// Whether the caller said it stopped waiting.
  bool isAbandoned = false;

  void answer(IceConfigurationAnswer answer) => _answer.complete(answer);
}
