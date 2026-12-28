import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';

/// `PUT /device/applications`, with the device's own Device JWT.
abstract interface class DeviceApplicationsRepository {
  /// Sends [inventory] once (twice if the Device JWT had to be renewed) and
  /// says how it ended. Never throws.
  Future<InventoryReport> report(ApplicationInventory inventory);
}
