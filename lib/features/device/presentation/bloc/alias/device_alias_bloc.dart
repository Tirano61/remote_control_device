import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:remote_control_device/core/async/timer_factory.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/usecases/read_device_identity.dart';
import 'package:remote_control_device/features/device/domain/usecases/save_device_alias.dart';

part 'device_alias_event.dart';
part 'device_alias_state.dart';

/// The names on the main screen, and the form that changes the alias.
///
/// Apart from `DeviceSessionBloc` on purpose: emitting a new READY there to
/// show a new name would ask the realtime channel to start again. Nothing
/// reads this bloc but the screen, so editing during an assistance touches
/// neither the assistance nor the inventory.
class DeviceAliasBloc extends Bloc<DeviceAliasEvent, DeviceAliasState> {
  DeviceAliasBloc({
    required DeviceIdentity device,
    required ReadDeviceIdentity readDeviceIdentity,
    required SaveDeviceAlias saveDeviceAlias,
    TimerFactory timerFactory = systemTimerFactory,
  }) : _readDeviceIdentity = readDeviceIdentity,
       _saveDeviceAlias = saveDeviceAlias,
       _timerFactory = timerFactory,
       super(DeviceAliasState(device: device)) {
    on<DeviceAliasEditRequested>(_onEditRequested);
    on<DeviceAliasDraftChanged>(_onDraftChanged);
    on<DeviceAliasSaveRequested>(_onSaveRequested);
    on<DeviceAliasRemoveRequested>(_onRemoveRequested);
    on<DeviceAliasEditCancelled>(_onEditCancelled);
    on<DeviceAliasConnectionRestored>(_onConnectionRestored);
    on<_SaveWaitElapsed>(
      (event, emit) => emit(state.copyWith(saveWait: () => null)),
    );
  }

  final ReadDeviceIdentity _readDeviceIdentity;
  final SaveDeviceAlias _saveDeviceAlias;
  final TimerFactory _timerFactory;

  /// Numbers the reads. A save, or a newer read, makes the answer of an older
  /// one worthless: it may describe the device as it was before.
  int _read = 0;

  /// The save whose outcome is still unknown, until the backend shows it or
  /// another save is confirmed.
  ({String? alias})? _unsettled;

  Timer? _waitTimer;

  Future<void> _onEditRequested(
    DeviceAliasEditRequested event,
    Emitter<DeviceAliasState> emit,
  ) async {
    if (state.editor != null) return;
    final shown = state.device.alias;
    emit(
      state.copyWith(
        editor: () => DeviceAliasEditor(draft: shown ?? '', refreshing: true),
        message: () => null,
      ),
    );

    final read = ++_read;
    final result = await _readDeviceIdentity();
    if (read != _read) return;

    switch (result) {
      case Err<DeviceIdentity>():
        _emitRefreshed(emit, message: const DeviceAliasNotRefreshedMessage());
      case Ok<DeviceIdentity>(value: final device):
        final settled = _settle(device);
        _emitRefreshed(
          emit,
          device: device,
          message: device.alias != shown && (state.editor?.touched ?? false)
              ? DeviceAliasChangedElsewhereMessage(device.alias)
              : settled || _unsettled == null
              ? null
              : DeviceAliasNotSeenMessage(device.alias),
        );
    }
  }

  void _emitRefreshed(
    Emitter<DeviceAliasState> emit, {
    DeviceIdentity? device,
    DeviceAliasMessage? message,
  }) {
    final editor = state.editor;
    emit(
      state.copyWith(
        device: device,
        // Closed meanwhile: the names are updated and nothing is said.
        message: editor == null ? null : () => message,
        editor: () => editor?.copyWith(
          refreshing: false,
          draft: device == null || editor.touched ? null : device.alias ?? '',
        ),
      ),
    );
  }

  void _onDraftChanged(
    DeviceAliasDraftChanged event,
    Emitter<DeviceAliasState> emit,
  ) {
    final editor = state.editor;
    if (editor == null || editor.saving || editor.draft == event.draft) return;
    emit(
      state.copyWith(
        editor: () => editor.copyWith(draft: event.draft, touched: true),
      ),
    );
  }

  Future<void> _onSaveRequested(
    DeviceAliasSaveRequested event,
    Emitter<DeviceAliasState> emit,
  ) async {
    if (state.canSave) await _save(state.editor!.draft, emit);
  }

  Future<void> _onRemoveRequested(
    DeviceAliasRemoveRequested event,
    Emitter<DeviceAliasState> emit,
  ) async {
    if (state.canRemove) await _save(null, emit);
  }

  /// Only reached with no other save running: [DeviceAliasState.canSave] and
  /// `saving` below are checked and set in the same turn.
  Future<void> _save(String? text, Emitter<DeviceAliasState> emit) async {
    final requested = DeviceAliasRules.normalize(text);
    _read++;
    emit(
      state.copyWith(
        editor: () => state.editor!.copyWith(saving: true, refreshing: false),
        message: () => null,
      ),
    );

    switch (await _saveDeviceAlias(requested)) {
      case DeviceAliasSaved(:final alias, :final device):
        _unsettled = null;
        emit(
          state.copyWith(
            device: device ?? state.device.withAlias(alias),
            editor: () => null,
            message: () => DeviceAliasSavedMessage(removed: alias == null),
          ),
        );
      case DeviceAliasRateLimited(:final retryAfter):
        _waitTimer?.cancel();
        _waitTimer = _timerFactory(
          retryAfter,
          () => add(const _SaveWaitElapsed()),
        );
        _emitNotSaved(emit, saveWait: retryAfter);
      case DeviceAliasRefused(:final failure):
        _emitNotSaved(emit, message: DeviceAliasRefusedMessage(failure));
      case DeviceAliasNotSeen(:final device):
        _unsettled = (alias: requested);
        _emitNotSaved(
          emit,
          device: device,
          message: DeviceAliasNotSeenMessage(device.alias),
        );
      case DeviceAliasUnconfirmed():
        _unsettled = (alias: requested);
        _emitNotSaved(emit, message: const DeviceAliasUnconfirmedMessage());
    }
  }

  /// The form stays open with what was written, now the user's to keep.
  void _emitNotSaved(
    Emitter<DeviceAliasState> emit, {
    DeviceIdentity? device,
    DeviceAliasMessage? message,
    Duration? saveWait,
  }) => emit(
    state.copyWith(
      device: device,
      editor: () => state.editor!.copyWith(saving: false, touched: true),
      message: () => message,
      saveWait: () => saveWait,
    ),
  );

  void _onEditCancelled(
    DeviceAliasEditCancelled event,
    Emitter<DeviceAliasState> emit,
  ) {
    final editor = state.editor;
    if (editor == null || editor.saving) return;
    emit(
      state.copyWith(
        editor: () => null,
        // Closing the form does not settle a save that is still in doubt.
        message: () => switch (state.message) {
          final DeviceAliasNotSeenMessage message => message,
          final DeviceAliasUnconfirmedMessage message => message,
          _ => null,
        },
      ),
    );
  }

  Future<void> _onConnectionRestored(
    DeviceAliasConnectionRestored event,
    Emitter<DeviceAliasState> emit,
  ) async {
    final editor = state.editor;
    if (_unsettled == null ||
        (editor != null && (editor.saving || editor.refreshing))) {
      return;
    }
    final read = ++_read;
    final result = await _readDeviceIdentity();
    if (read != _read) return;
    if (result case Ok<DeviceIdentity>(value: final device)) {
      final settled = _settle(device);
      final written = state.editor;
      emit(
        state.copyWith(
          device: device,
          message: () => settled
              ? DeviceAliasSavedMessage(removed: device.alias == null)
              : DeviceAliasNotSeenMessage(device.alias),
          // The form closes if all it holds is what turned out to be saved.
          editor: () =>
              settled &&
                  written != null &&
                  DeviceAliasRules.normalize(written.draft) == device.alias
              ? null
              : written,
        ),
      );
    }
  }

  /// Whether [device] shows the save that was in doubt, which ends the doubt.
  bool _settle(DeviceIdentity device) {
    final unsettled = _unsettled;
    if (unsettled == null || unsettled.alias != device.alias) return false;
    _unsettled = null;
    return true;
  }

  @override
  Future<void> close() {
    _waitTimer?.cancel();
    return super.close();
  }
}
