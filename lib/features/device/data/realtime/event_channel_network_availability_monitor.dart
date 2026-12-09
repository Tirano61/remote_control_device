import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:remote_control_device/features/device/domain/realtime/network_availability.dart';

/// [NetworkAvailabilityMonitor] over the Android `NetworkAvailabilityChannel`
/// (`ConnectivityManager.registerDefaultNetworkCallback`).
///
/// The platform side registers its callback when this stream gets its first
/// listener and unregisters it when the last one leaves, so nothing runs while
/// nobody cares. An event it cannot read is dropped, and a platform error ends
/// nothing: the channel goes silent and the transport's own backoff stays in
/// charge, which is exactly the behaviour without this class.
class EventChannelNetworkAvailabilityMonitor
    implements NetworkAvailabilityMonitor {
  EventChannelNetworkAvailabilityMonitor({
    EventChannel channel = const EventChannel(channelName),
  }) : _changes = channel
           .receiveBroadcastStream()
           .handleError(
             (Object error) => _log(
               'the platform stopped reporting the network '
               '(${error.runtimeType})',
             ),
           )
           .map(parseNetworkAvailabilityEvent)
           .where((change) => change != null)
           .cast<NetworkAvailabilityChange>();

  static const String channelName =
      'remote_control_device/network_availability';

  final Stream<NetworkAvailabilityChange> _changes;

  @override
  Stream<NetworkAvailabilityChange> get changes => _changes;

  static void _log(String message) {
    if (kDebugMode) developer.log(message, name: 'network');
  }
}

/// Reads one platform event: `{change: available|validated|lost, ...}`.
/// Anything else is `null`.
@visibleForTesting
NetworkAvailabilityChange? parseNetworkAvailabilityEvent(Object? event) {
  if (event is! Map) return null;
  return switch (event['change']) {
    'available' => NetworkAvailabilityChange.available,
    'validated' => NetworkAvailabilityChange.validated,
    'lost' => NetworkAvailabilityChange.lost,
    _ => null,
  };
}
