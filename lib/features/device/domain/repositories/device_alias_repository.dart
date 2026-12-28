import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';

abstract interface class DeviceAliasRepository {
  /// `PUT /device/alias`. `null` removes it.
  Future<DeviceAliasAnswer> save(String? alias);

  /// `GET /device-auth/check-status`: the contract has no `GET` of the alias
  /// alone, and no event for a change an admin makes.
  Future<Result<DeviceIdentity>> readIdentity();
}
