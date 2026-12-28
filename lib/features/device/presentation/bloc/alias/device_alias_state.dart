part of 'device_alias_bloc.dart';

class DeviceAliasState extends Equatable {
  const DeviceAliasState({
    required this.device,
    this.editor,
    this.message,
    this.saveWait,
  });

  /// The names as last read from the backend, or stored in it.
  final DeviceIdentity device;

  /// `null` while the alias is only being shown.
  final DeviceAliasEditor? editor;

  final DeviceAliasMessage? message;

  /// Set after a `429`, for as long as saving has to wait: the wait the
  /// backend asked for, not a countdown.
  final Duration? saveWait;

  bool get canSave {
    final editor = this.editor;
    return editor != null &&
        !editor.saving &&
        saveWait == null &&
        editor.problem == null;
  }

  bool get canRemove =>
      editor != null &&
      !editor!.saving &&
      saveWait == null &&
      device.alias != null;

  DeviceAliasState copyWith({
    DeviceIdentity? device,
    DeviceAliasEditor? Function()? editor,
    DeviceAliasMessage? Function()? message,
    Duration? Function()? saveWait,
  }) => DeviceAliasState(
    device: device ?? this.device,
    editor: editor == null ? this.editor : editor(),
    message: message == null ? this.message : message(),
    saveWait: saveWait == null ? this.saveWait : saveWait(),
  );

  @override
  List<Object?> get props => [device, editor, message, saveWait];
}

/// The form. Kept here and not in the text field, which a rotation rebuilds.
class DeviceAliasEditor extends Equatable {
  const DeviceAliasEditor({
    required this.draft,
    this.touched = false,
    this.refreshing = false,
    this.saving = false,
  });

  final String draft;

  /// Whether the user wrote something: from then on nothing replaces it.
  final bool touched;

  /// Reading the current alias, which an admin may have changed.
  final bool refreshing;

  /// Saving, or finding out how a save without an answer ended.
  final bool saving;

  DeviceAliasProblem? get problem => DeviceAliasRules.check(draft);

  DeviceAliasEditor copyWith({
    String? draft,
    bool? touched,
    bool? refreshing,
    bool? saving,
  }) => DeviceAliasEditor(
    draft: draft ?? this.draft,
    touched: touched ?? this.touched,
    refreshing: refreshing ?? this.refreshing,
    saving: saving ?? this.saving,
  );

  @override
  List<Object?> get props => [draft, touched, refreshing, saving];
}

/// What the user has to be told about the alias.
sealed class DeviceAliasMessage extends Equatable {
  const DeviceAliasMessage();

  @override
  List<Object?> get props => [];
}

/// Confirmed by the backend.
final class DeviceAliasSavedMessage extends DeviceAliasMessage {
  const DeviceAliasSavedMessage({required this.removed});

  final bool removed;

  @override
  List<Object?> get props => [removed];
}

/// The current alias could not be read when the form was opened: the one shown
/// is the last known.
final class DeviceAliasNotRefreshedMessage extends DeviceAliasMessage {
  const DeviceAliasNotRefreshedMessage();
}

/// The alias turned out to be another one after the user had begun writing.
final class DeviceAliasChangedElsewhereMessage extends DeviceAliasMessage {
  const DeviceAliasChangedElsewhereMessage(this.current);

  final String? current;

  @override
  List<Object?> get props => [current];
}

/// Refused: nothing was saved.
final class DeviceAliasRefusedMessage extends DeviceAliasMessage {
  const DeviceAliasRefusedMessage(this.failure);

  final Failure failure;

  @override
  List<Object?> get props => [failure];
}

/// The save got no answer; the backend had [current] when asked afterwards.
/// It can still arrive.
final class DeviceAliasNotSeenMessage extends DeviceAliasMessage {
  const DeviceAliasNotSeenMessage(this.current);

  final String? current;

  @override
  List<Object?> get props => [current];
}

/// The save got no answer and neither did the question. It can still arrive.
final class DeviceAliasUnconfirmedMessage extends DeviceAliasMessage {
  const DeviceAliasUnconfirmedMessage();
}
