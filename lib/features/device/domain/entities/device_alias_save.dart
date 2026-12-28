import 'package:equatable/equatable.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';

/// What `PUT /device/alias` answered.
sealed class DeviceAliasAnswer extends Equatable {
  const DeviceAliasAnswer();

  @override
  List<Object?> get props => [];
}

/// `200`: the alias as it was stored.
final class DeviceAliasStored extends DeviceAliasAnswer {
  const DeviceAliasStored(this.alias);

  final String? alias;

  @override
  List<Object?> get props => [alias];
}

/// `429 DEVICE_ALIAS_RATE_LIMITED`: nothing changed.
final class DeviceAliasRateLimited extends DeviceAliasAnswer
    implements DeviceAliasSave {
  const DeviceAliasRateLimited(this.retryAfter);

  final Duration retryAfter;

  @override
  List<Object?> get props => [retryAfter];
}

/// It was refused, or never sent: nothing changed.
final class DeviceAliasRefused extends DeviceAliasAnswer
    implements DeviceAliasSave {
  const DeviceAliasRefused(this.failure);

  final Failure failure;

  @override
  List<Object?> get props => [failure];
}

/// No usable answer — a timeout, a lost connection, a 5xx, a body that is not
/// the contract's. The change may be stored, or may still arrive.
final class DeviceAliasUnanswered extends DeviceAliasAnswer {
  const DeviceAliasUnanswered();
}

/// How a save ended, once whatever could be asked was asked.
sealed class DeviceAliasSave extends Equatable {
  const DeviceAliasSave();
}

/// The backend holds the alias that was asked for. [device] is what it said
/// about the device when it had to be asked; `null` when the save itself was
/// answered.
final class DeviceAliasSaved extends DeviceAliasSave {
  const DeviceAliasSaved(this.alias, {this.device});

  final String? alias;
  final DeviceIdentity? device;

  @override
  List<Object?> get props => [alias, device];
}

/// The save got no answer, and the backend still showed another alias when it
/// was asked. **Not** proof that the save failed: it can still arrive.
final class DeviceAliasNotSeen extends DeviceAliasSave {
  const DeviceAliasNotSeen(this.device);

  final DeviceIdentity device;

  @override
  List<Object?> get props => [device];
}

/// The save got no answer and the backend could not be asked either.
final class DeviceAliasUnconfirmed extends DeviceAliasSave {
  const DeviceAliasUnconfirmed();

  @override
  List<Object?> get props => [];
}
