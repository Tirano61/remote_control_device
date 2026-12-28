import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/usecases/save_device_alias.dart';

import '../../../fakes/device_alias_fakes.dart';
import '../../../fakes/device_fakes.dart';

void main() {
  group('rules (docs/backend/ENDPOINTS.md, "Alias rules")', () {
    test('trims the ends, keeps inner spaces, and blank is no alias', () {
      expect(DeviceAliasRules.normalize('  Balanza  Norte '), 'Balanza  Norte');
      expect(DeviceAliasRules.normalize('   '), isNull);
      expect(DeviceAliasRules.normalize(''), isNull);
      expect(DeviceAliasRules.normalize(null), isNull);
      expect(DeviceAliasRules.check(''), isNull);
    });

    test('60 code points after trimming, not UTF-16 units', () {
      expect(DeviceAliasRules.check('  ${'ñ' * 60}  '), isNull);
      expect(DeviceAliasRules.check('a' * 61), DeviceAliasProblem.tooLong);
      // 120 UTF-16 units.
      expect(DeviceAliasRules.check('😀' * 60), isNull);
      expect(DeviceAliasRules.check('😀' * 61), DeviceAliasProblem.tooLong);
    });

    test('one line of printable text', () {
      expect(DeviceAliasRules.check('Báscula Nº 1 (Sur) 😀'), isNull);
      for (final text in [
        'a\tb',
        'a\nb',
        'a\u0000b',
        'a\u202Eb',
        'a\u200Bb',
        'a\u2028b',
        'a\u2029b',
        '👨\u200D👩\u200D👧',
      ]) {
        expect(
          DeviceAliasRules.check(text),
          DeviceAliasProblem.unsupportedCharacter,
          reason: text.runes.toList().toString(),
        );
      }
    });
  });

  test('the publicId standing in for a missing name is not a name', () {
    const unnamed = DeviceIdentity(
      id: testDeviceId,
      publicId: testPublicId,
      name: testPublicId,
      isActive: true,
    );
    expect(unnamed.administrativeName, isNull);
    expect(testIdentity.administrativeName, testDeviceName);
  });

  group('SaveDeviceAlias', () {
    late FakeDeviceAliasRepository repository;
    late SaveDeviceAlias save;

    setUp(() {
      repository = FakeDeviceAliasRepository();
      save = SaveDeviceAlias(repository);
    });

    test('an answered save asks nothing else', () async {
      expect(await save(' Norte '), const DeviceAliasSaved('Norte'));
      expect(repository.saves, ['Norte']);
      expect(repository.readCount, 0);
    });

    test('without an answer, but stored: saved', () async {
      repository
        ..saveQueue.add(const DeviceAliasUnanswered())
        ..device = testIdentity.withAlias('Norte');
      expect(
        await save('Norte'),
        DeviceAliasSaved('Norte', device: testIdentity.withAlias('Norte')),
      );
      expect(repository.saves, hasLength(1), reason: 'never sent twice');
    });

    test('without an answer and another alias stored: not seen', () async {
      repository
        ..saveQueue.add(const DeviceAliasUnanswered())
        ..device = testIdentity.withAlias('Sur');
      expect(
        await save('Norte'),
        DeviceAliasNotSeen(testIdentity.withAlias('Sur')),
      );
    });

    test('without an answer to either: unconfirmed', () async {
      repository
        ..saveQueue.add(const DeviceAliasUnanswered())
        ..readResult = const Err(NetworkFailure());
      expect(await save('Norte'), const DeviceAliasUnconfirmed());
    });

    test('a refusal is final and asks nothing', () async {
      repository.saveQueue.add(const DeviceAliasRefused(ValidationFailure()));
      expect(
        await save('Norte'),
        const DeviceAliasRefused(ValidationFailure()),
      );
      expect(repository.readCount, 0);
    });
  });
}
