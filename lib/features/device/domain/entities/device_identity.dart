import 'package:equatable/equatable.dart';

/// Public device information returned by `POST /device-auth/login` and
/// `GET /device-auth/check-status`.
///
/// Nothing here is sensitive; [publicId] is an identifier, not a credential,
/// and may be displayed to the user.
class DeviceIdentity extends Equatable {
  const DeviceIdentity({
    required this.id,
    required this.publicId,
    required this.name,
    required this.isActive,
    this.alias,
  });

  /// Backend UUID.
  final String id;

  /// Human-readable identifier, formatted `384-729-142`.
  final String publicId;

  /// The administrative name, e.g. `Tablet Tolva 01`. When the device has none
  /// the backend sends the [publicId] here, never `null`: see
  /// [administrativeName].
  final String name;

  /// The name the person using the tablet gave it, or `null`. An admin can
  /// change it too.
  final String? alias;

  final bool isActive;

  /// [name], or `null` when it is only the [publicId] standing in for it.
  String? get administrativeName => name == publicId ? null : name;

  DeviceIdentity withAlias(String? alias) => DeviceIdentity(
    id: id,
    publicId: publicId,
    name: name,
    alias: alias,
    isActive: isActive,
  );

  @override
  List<Object?> get props => [id, publicId, name, alias, isActive];
}
