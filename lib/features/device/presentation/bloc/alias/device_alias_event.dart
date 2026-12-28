part of 'device_alias_bloc.dart';

sealed class DeviceAliasEvent extends Equatable {
  const DeviceAliasEvent();

  @override
  List<Object?> get props => [];
}

final class DeviceAliasEditRequested extends DeviceAliasEvent {
  const DeviceAliasEditRequested();
}

final class DeviceAliasDraftChanged extends DeviceAliasEvent {
  const DeviceAliasDraftChanged(this.draft);

  final String draft;

  @override
  List<Object?> get props => [draft];
}

/// Save what is written. Empty removes the alias.
final class DeviceAliasSaveRequested extends DeviceAliasEvent {
  const DeviceAliasSaveRequested();
}

/// Remove the alias, whatever is written.
final class DeviceAliasRemoveRequested extends DeviceAliasEvent {
  const DeviceAliasRemoveRequested();
}

final class DeviceAliasEditCancelled extends DeviceAliasEvent {
  const DeviceAliasEditCancelled();
}

/// The realtime channel is up again: a good moment to find out about a save
/// that got no answer.
final class DeviceAliasConnectionRestored extends DeviceAliasEvent {
  const DeviceAliasConnectionRestored();
}

final class _SaveWaitElapsed extends DeviceAliasEvent {
  const _SaveWaitElapsed();
}
