import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/presentation/bloc/alias/device_alias_bloc.dart';

import '../../../fakes/device_alias_fakes.dart';
import '../../../fakes/device_fakes.dart';
import '../../../fakes/manual_timers.dart';

void main() {
  late FakeDeviceAliasRepository repository;
  late ManualTimers timers;
  late DeviceAliasBloc bloc;

  void build({String? alias}) {
    repository = FakeDeviceAliasRepository(testIdentity.withAlias(alias));
    timers = ManualTimers();
    bloc = buildAliasBloc(repository, timerFactory: timers.factory);
    addTearDown(bloc.close);
  }

  Future<void> send(DeviceAliasEvent event) async {
    bloc.add(event);
    await pumpEventQueue();
  }

  Future<void> write(String text) async {
    if (bloc.state.editor == null) await send(const DeviceAliasEditRequested());
    await send(DeviceAliasDraftChanged(text));
  }

  Future<void> save(String text) async {
    await write(text);
    await send(const DeviceAliasSaveRequested());
  }

  test('new, changed and removed', () async {
    build();
    await save(' Norte ');
    expect(bloc.state.device.alias, 'Norte');
    expect(bloc.state.editor, isNull);
    expect(bloc.state.message, const DeviceAliasSavedMessage(removed: false));

    await save('Sur');
    expect(bloc.state.device.alias, 'Sur');

    await send(const DeviceAliasEditRequested());
    await send(const DeviceAliasRemoveRequested());
    expect(bloc.state.device.alias, isNull);
    expect(bloc.state.message, const DeviceAliasSavedMessage(removed: true));
    expect(repository.saves, ['Norte', 'Sur', null]);
  });

  test('saving it empty removes it', () async {
    build(alias: 'Norte');
    await save('   ');
    expect(repository.saves, [null]);
    expect(bloc.state.device.alias, isNull);
  });

  group('opening the form', () {
    test('shows what an admin changed, every time', () async {
      build(alias: 'Norte');
      for (final changed in ['Sur', 'Este', null]) {
        repository.device = testIdentity.withAlias(changed);
        await send(const DeviceAliasEditRequested());
        expect(bloc.state.editor!.draft, changed ?? '');
        expect(bloc.state.device.alias, changed);
        await send(const DeviceAliasEditCancelled());
      }
      expect(repository.readCount, 3);
    });

    test('never replaces what was written meanwhile', () async {
      build(alias: 'Norte');
      repository
        ..device = testIdentity.withAlias('Sur')
        ..readGate = Completer();
      await write('Mi balanza');
      repository.readGate!.complete();
      await pumpEventQueue();

      expect(bloc.state.editor!.draft, 'Mi balanza');
      expect(bloc.state.device.alias, 'Sur');
      expect(
        bloc.state.message,
        const DeviceAliasChangedElsewhereMessage('Sur'),
      );
    });

    test('still allows editing when the read fails', () async {
      build(alias: 'Norte');
      repository.readResult = const Err(NetworkFailure());
      await send(const DeviceAliasEditRequested());
      expect(bloc.state.message, const DeviceAliasNotRefreshedMessage());
      expect(bloc.state.editor!.draft, 'Norte');
      expect(bloc.state.canSave, isTrue);
    });

    test('a read answered after a save does not bring the old one back',
        () async {
      build(alias: 'Norte');
      repository.readGate = Completer();
      await save('Sur');
      repository.readGate!.complete();
      await pumpEventQueue();
      expect(bloc.state.device.alias, 'Sur');
      expect(bloc.state.message, const DeviceAliasSavedMessage(removed: false));
    });
  });

  test('an invalid text is not sent', () async {
    build();
    await save('a' * 61);
    await save('a\u200Bb');
    expect(repository.saves, isEmpty);
    expect(bloc.state.editor!.draft, 'a\u200Bb');
  });

  test('one save at a time, and what is written stays put meanwhile', () async {
    build(alias: 'Norte');
    await write('Sur');
    repository.saveGate = Completer();
    bloc
      ..add(const DeviceAliasSaveRequested())
      ..add(const DeviceAliasSaveRequested())
      ..add(const DeviceAliasRemoveRequested())
      ..add(const DeviceAliasDraftChanged('otra cosa'))
      ..add(const DeviceAliasEditCancelled());
    await pumpEventQueue();
    expect(bloc.state.editor!.saving, isTrue);
    expect(bloc.state.editor!.draft, 'Sur');
    repository.saveGate!.complete();
    await pumpEventQueue();
    expect(repository.saves, ['Sur']);
    expect(bloc.state.device.alias, 'Sur');
  });

  test('a refusal keeps what was written', () async {
    build(alias: 'Norte');
    for (final failure in const [
      ValidationFailure(),
      AuthFailure(),
      ServerFailure(statusCode: 429),
    ]) {
      repository.saveQueue.add(DeviceAliasRefused(failure));
      await save('Sur');
      expect(bloc.state.editor!.draft, 'Sur');
      expect(bloc.state.message, DeviceAliasRefusedMessage(failure));
      expect(bloc.state.device.alias, 'Norte');
      expect(bloc.state.canSave, isTrue);
    }
  });

  test('a 429 blocks saving for as long as the backend asked', () async {
    build(alias: 'Norte');
    repository.saveQueue.add(
      const DeviceAliasRateLimited(Duration(seconds: 6)),
    );
    await save('Sur');
    expect(bloc.state.saveWait, const Duration(seconds: 6));

    // Closing and opening the form is not a way around it.
    await send(const DeviceAliasEditCancelled());
    await save('Sur');
    await send(const DeviceAliasRemoveRequested());
    expect(repository.saves, ['Sur']);

    timers.elapse(const Duration(seconds: 6));
    await pumpEventQueue();
    await send(const DeviceAliasSaveRequested());
    expect(repository.saves, ['Sur', 'Sur']);
    expect(bloc.state.device.alias, 'Sur');
  });

  group('a save without an answer', () {
    Future<void> saveBlind() async {
      build(alias: 'Norte');
      await write('Sur');
      repository
        ..saveQueue.add(const DeviceAliasUnanswered())
        ..readResult = const Err(NetworkFailure());
      await send(const DeviceAliasSaveRequested());
    }

    test('says it could not be confirmed, and closing keeps saying it',
        () async {
      await saveBlind();
      expect(bloc.state.message, const DeviceAliasUnconfirmedMessage());
      expect(bloc.state.editor!.draft, 'Sur');
      await send(const DeviceAliasEditCancelled());
      expect(bloc.state.message, const DeviceAliasUnconfirmedMessage());
    });

    test('back online it is found out: it had arrived', () async {
      await saveBlind();
      repository
        ..readResult = null
        ..device = testIdentity.withAlias('Sur');
      await send(const DeviceAliasConnectionRestored());
      expect(bloc.state.device.alias, 'Sur');
      expect(bloc.state.editor, isNull);
      expect(bloc.state.message, const DeviceAliasSavedMessage(removed: false));
      expect(repository.saves, ['Sur'], reason: 'never sent again by itself');
    });

    test('finding out does not close a form with something else in it',
        () async {
      await saveBlind();
      await write('Oeste');
      repository
        ..readResult = null
        ..device = testIdentity.withAlias('Sur');
      await send(const DeviceAliasConnectionRestored());
      expect(bloc.state.editor!.draft, 'Oeste');
      expect(bloc.state.device.alias, 'Sur');
    });

    test('not there yet, and then it arrives late', () async {
      await saveBlind();
      repository.readResult = null;
      await send(const DeviceAliasConnectionRestored());
      expect(bloc.state.message, const DeviceAliasNotSeenMessage('Norte'));
      await send(const DeviceAliasEditCancelled());
      expect(bloc.state.message, const DeviceAliasNotSeenMessage('Norte'));

      repository.device = testIdentity.withAlias('Sur');
      await send(const DeviceAliasEditRequested());
      expect(bloc.state.editor!.draft, 'Sur');
      expect(bloc.state.message, isNull);
    });
  });

  test('a reconnection with nothing in doubt asks nothing', () async {
    build(alias: 'Norte');
    await send(const DeviceAliasConnectionRestored());
    expect(repository.readCount, 0);
  });
}
