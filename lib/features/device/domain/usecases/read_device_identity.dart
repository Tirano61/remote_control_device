import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/repositories/device_alias_repository.dart';

/// The device's names as the backend has them now.
///
/// Unlike `CheckDeviceStatus`, which belongs to the startup decision, it
/// renews an expired Device JWT and never changes the session.
class ReadDeviceIdentity {
  const ReadDeviceIdentity(this._repository);

  final DeviceAliasRepository _repository;

  Future<Result<DeviceIdentity>> call() => _repository.readIdentity();
}
