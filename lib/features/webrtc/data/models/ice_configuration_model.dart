import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/features/device/data/models/json_parsing.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/issued_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';

/// The `200` of `GET /device/remote-sessions/:id/ice-config`, documented in
/// `docs/backend/ENDPOINTS.md`:
///
/// ```json
/// {
///   "iceServers": [
///     { "urls": ["stun:turn.example.net:3478"] },
///     { "urls": ["turn:turn.example.net:3478?transport=udp"],
///       "username": "...", "credential": "..." }
///   ],
///   "iceTransportPolicy": "all",
///   "expiresAt": "2026-12-15T14:40:00.000Z",
///   "ttlSeconds": 3600
/// }
/// ```
///
/// It is taken whole or not at all. A single entry that does not match the
/// contract refuses the entire response: half a configuration would connect
/// some tablets and silently not others. Nothing is coerced either — a number
/// where a string belongs is an error, not its `toString()`.
///
/// Every error names the field and its position, never the value: a malformed
/// URL may have a credential written into it. Fields the contract does not
/// name are ignored, so the backend can add some.
class IceConfigurationModel {
  const IceConfigurationModel._({
    required this.configuration,
    required this.ttl,
    required this.expiresAt,
  });

  factory IceConfigurationModel.fromJson(Map<String, dynamic> json) {
    final servers = _serversFrom(json['iceServers']);
    final policy = _policyFrom(json['iceTransportPolicy']);
    final ttl = _ttlFrom(json['ttlSeconds']);
    final expiresAt = _instantFrom(json['expiresAt']);

    // "`null` exactly when the response has no credential". With credentials
    // and no validity there would be no telling when they stop working.
    final hasCredentials = servers.any((server) => server.credential != null);
    if (hasCredentials != (ttl != null)) throw _malformed('ttlSeconds');
    if (hasCredentials != (expiresAt != null)) throw _malformed('expiresAt');
    if (policy == WebRtcIceTransportPolicy.relay && !hasCredentials) {
      // Nothing to relay through: no connection could ever be built with it.
      throw _malformed('iceTransportPolicy');
    }

    return IceConfigurationModel._(
      configuration: WebRtcIceConfiguration(servers, transportPolicy: policy),
      ttl: ttl,
      expiresAt: expiresAt,
    );
  }

  final WebRtcIceConfiguration configuration;
  final Duration? ttl;
  final DateTime? expiresAt;

  IssuedIceConfiguration toEntity(String remoteSessionId) =>
      IssuedIceConfiguration(
        remoteSessionId: remoteSessionId,
        configuration: configuration,
        ttl: ttl,
        expiresAt: expiresAt,
      );

  /// Longer than any temporary credential the backend can issue (it allows up
  /// to a day). Anything above is not a validity.
  static const Duration _maxTtl = Duration(days: 7);

  static List<WebRtcIceServer> _serversFrom(Object? value) {
    if (value is! List) throw _malformed('iceServers');
    return [
      for (final (index, server) in value.indexed)
        _serverFrom(server, 'iceServers[$index]'),
    ];
  }

  static WebRtcIceServer _serverFrom(Object? value, String at) {
    if (value is! Map<String, dynamic>) throw _malformed(at);

    final urls = value['urls'];
    if (urls is! List || urls.isEmpty) throw _malformed('$at.urls');
    var needsCredentials = false;
    for (final (index, url) in urls.indexed) {
      final kind = url is String ? _kindOf(url) : null;
      if (kind == null) throw _malformed('$at.urls[$index]');
      if (kind == _IceUrlKind.turn) needsCredentials = true;
    }

    if (!needsCredentials) {
      // Only the TURN entry carries them. On a STUN one they mean the response
      // is not the one this client knows.
      if (value['username'] != null) throw _malformed('$at.username');
      if (value['credential'] != null) throw _malformed('$at.credential');
      return WebRtcIceServer(List.unmodifiable(urls.cast<String>()));
    }
    return WebRtcIceServer(
      List.unmodifiable(urls.cast<String>()),
      username: _secretFrom(value['username'], '$at.username'),
      credential: _secretFrom(value['credential'], '$at.credential'),
    );
  }

  static String _secretFrom(Object? value, String at) {
    if (value is! String || value.isEmpty) throw _malformed(at);
    return value;
  }

  static WebRtcIceTransportPolicy _policyFrom(Object? value) => switch (value) {
    'all' => WebRtcIceTransportPolicy.all,
    'relay' => WebRtcIceTransportPolicy.relay,
    _ => throw _malformed('iceTransportPolicy'),
  };

  static Duration? _ttlFrom(Object? value) {
    if (value == null) return null;
    if (value is! int || value < 1 || value > _maxTtl.inSeconds) {
      throw _malformed('ttlSeconds');
    }
    return Duration(seconds: value);
  }

  static DateTime? _instantFrom(Object? value) {
    if (value == null) return null;
    final instant = value is String ? DateTime.tryParse(value) : null;
    if (instant == null) throw _malformed('expiresAt');
    return instant;
  }

  static ServerApiException _malformed(String field) =>
      ServerApiException(debugDetail: 'missing or invalid field "$field"');

  // -------------------------------------------------------------------- URLs

  /// `scheme:host[:port]`, plus `?transport=udp|tcp` for TURN: the forms the
  /// backend's own configuration accepts. No user, path or other parameter.
  static final RegExp _url = RegExp(
    r'^(stuns?|turns?):(\[[^\[\]]+\]|[^:\[\]?]+)(?::(\d{1,5}))?'
    r'(\?transport=(?:udp|tcp))?$',
  );

  static final RegExp _dnsLabel = RegExp(
    r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$',
  );

  static final RegExp _digits = RegExp(r'^\d+$');

  static _IceUrlKind? _kindOf(String url) {
    final match = _url.firstMatch(url);
    if (match == null || !_isHost(match[2]!) || !_isPort(match[3])) return null;
    if (match[1]!.startsWith('turn')) return _IceUrlKind.turn;
    return match[4] == null ? _IceUrlKind.stun : null;
  }

  static bool _isPort(String? port) {
    if (port == null) return true;
    final value = int.parse(port);
    return value >= 1 && value <= 65535;
  }

  static bool _isHost(String host) {
    if (host.startsWith('[')) {
      return _parses(
        () => Uri.parseIPv6Address(host.substring(1, host.length - 1)),
      );
    }
    final labels = host.split('.');
    if (_digits.hasMatch(labels.last)) {
      // All digits at the end is an IPv4 address or nothing: `999.1.1.1` is
      // not a name either.
      return _parses(() => Uri.parseIPv4Address(host));
    }
    return host.length <= 253 && labels.every(_dnsLabel.hasMatch);
  }

  static bool _parses(void Function() parse) {
    try {
      parse();
      return true;
    } on FormatException {
      return false;
    }
  }
}

enum _IceUrlKind { stun, turn }

/// Reads the model out of a decoded response body.
IceConfigurationModel iceConfigurationFromBody(dynamic body) =>
    IceConfigurationModel.fromJson(asJsonObject(body));
