import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:remote_control_device/core/async/timer_factory.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/repositories/device_alias_repository.dart';
import 'package:remote_control_device/features/device/domain/usecases/read_device_identity.dart';
import 'package:remote_control_device/features/device/domain/usecases/save_device_alias.dart';
import 'package:remote_control_device/features/device/presentation/bloc/alias/device_alias_bloc.dart';

import 'device_fakes.dart';

/// A backend that stores the alias, with answers a test can replace.
class FakeDeviceAliasRepository implements DeviceAliasRepository {
  FakeDeviceAliasRepository([this.device = testIdentity]);

  /// What the backend holds.
  DeviceIdentity device;

  /// Answers consumed one per save instead of storing anything.
  final List<DeviceAliasAnswer> saveQueue = [];

  /// When set, every read answers it instead of [device].
  Result<DeviceIdentity>? readResult;

  /// When set, the call waits for it before looking at anything above.
  Completer<void>? saveGate;
  Completer<void>? readGate;

  final List<String?> saves = [];
  int readCount = 0;

  @override
  Future<DeviceAliasAnswer> save(String? alias) async {
    saves.add(alias);
    await saveGate?.future;
    if (saveQueue.isNotEmpty) return saveQueue.removeAt(0);
    device = device.withAlias(alias);
    return DeviceAliasStored(alias);
  }

  @override
  Future<Result<DeviceIdentity>> readIdentity() async {
    readCount++;
    // What it held when it was asked: an answer can arrive late.
    final answer = readResult ?? Ok(device);
    await readGate?.future;
    return answer;
  }
}

DeviceAliasBloc buildAliasBloc(
  FakeDeviceAliasRepository repository, {
  DeviceIdentity? shown,
  TimerFactory timerFactory = systemTimerFactory,
}) => DeviceAliasBloc(
  device: shown ?? repository.device,
  readDeviceIdentity: ReadDeviceIdentity(repository),
  saveDeviceAlias: SaveDeviceAlias(repository),
  timerFactory: timerFactory,
);

/// What `DeviceGate` puts around the main screen.
Widget withAliasBloc(Widget child, [FakeDeviceAliasRepository? repository]) =>
    BlocProvider(
      create: (_) => buildAliasBloc(repository ?? FakeDeviceAliasRepository()),
      child: child,
    );
