import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';

/// Body of `PUT /device/applications`. Any key the contract does not list is a
/// `400`: no name, no device id, no time.
class ApplicationInventoryRequestModel {
  const ApplicationInventoryRequestModel(this._inventory);

  final ApplicationInventory _inventory;

  Map<String, dynamic> toJson() => {
    'applications': [
      for (final application in _inventory.applications)
        {
          'packageId': application.packageId,
          'installed': application.installed,
          // Absent means unknown, and is the only thing allowed when it is
          // not installed.
          'versionName': ?application.versionName,
          'versionCode': ?application.versionCode,
        },
    ],
  };
}
