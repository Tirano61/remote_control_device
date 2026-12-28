import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/repositories/device_alias_repository.dart';

/// Saves the alias and, when the save got no answer, asks the backend what it
/// has before saying anything.
///
/// It is never sent again on its own: the user decides, looking at the result.
class SaveDeviceAlias {
  const SaveDeviceAlias(this._repository);

  final DeviceAliasRepository _repository;

  /// [text] as typed; empty or `null` removes the alias.
  Future<DeviceAliasSave> call(String? text) async {
    final alias = DeviceAliasRules.normalize(text);
    return switch (await _repository.save(alias)) {
      DeviceAliasStored(:final alias) => DeviceAliasSaved(alias),
      final DeviceAliasRateLimited limited => limited,
      final DeviceAliasRefused refused => refused,
      DeviceAliasUnanswered() => await _askWhatIsStored(alias),
    };
  }

  Future<DeviceAliasSave> _askWhatIsStored(String? alias) async =>
      switch (await _repository.readIdentity()) {
        Ok<DeviceIdentity>(:final value) when value.alias == alias =>
          DeviceAliasSaved(alias, device: value),
        Ok<DeviceIdentity>(:final value) => DeviceAliasNotSeen(value),
        Err<DeviceIdentity>() => const DeviceAliasUnconfirmed(),
      };
}
