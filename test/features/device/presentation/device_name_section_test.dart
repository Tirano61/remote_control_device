import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/app_theme.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_signal.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/widgets/brand_logo.dart';
import 'package:remote_control_device/features/device/presentation/widgets/device_name_section.dart';

import '../../../fakes/device_alias_fakes.dart';
import '../../../fakes/device_fakes.dart';
import '../../../fakes/realtime_fakes.dart';

void main() {
  final edit = find.byKey(DeviceNameSection.editButtonKey);
  final field = find.byKey(DeviceNameSection.fieldKey);
  final save = find.byKey(DeviceNameSection.saveButtonKey);
  final remove = find.byKey(DeviceNameSection.removeButtonKey);
  final cancel = find.byKey(DeviceNameSection.cancelButtonKey);

  late FakeDeviceAliasRepository repository;
  late FakeDeviceRealtimeClient client;
  late DeviceRealtimeBloc realtime;

  void turn(WidgetTester tester, Size size, {double textScale = 1}) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> pump(
    WidgetTester tester, {
    String? alias = 'Norte',
    DeviceIdentity device = testIdentity,
  }) async {
    repository = FakeDeviceAliasRepository(device.withAlias(alias));
    client = FakeDeviceRealtimeClient();
    realtime = DeviceRealtimeBloc(
      client: client,
      tokenStore: InMemoryDeviceTokenStore()..save(testDeviceJwt),
      renewDeviceToken: RenewDeviceToken(
        loadDeviceCredentials: LoadDeviceCredentials(
          FakeDeviceCredentialsStorage(testCredentials),
        ),
        authenticateDevice: AuthenticateDevice(FakeDeviceAuthRepository()),
      ),
    );
    addTearDown(realtime.close);
    // The same nesting as the main screen, which is what a rotation rebuilds.
    await tester.pumpWidget(
      BlocProvider.value(
        value: realtime,
        child: withAliasBloc(
          MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(24),
                  child: BrandLogoLayout(
                    belowLogo: DeviceGivenNames(),
                    child: SizedBox(width: 372, child: DeviceNameSection()),
                  ),
                ),
              ),
            ),
          ),
          repository,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, Finder finder) =>
      tester.widget<ButtonStyleButton>(finder).onPressed != null;

  testWidgets('shows the three names, and offers to change its own', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Norte'), findsOneWidget);
    expect(find.text(testPublicId), findsOneWidget);
    expect(find.text(testDeviceName), findsOneWidget);
    expect(find.text('Editar'), findsOneWidget);
  });

  testWidgets('without an administrative name the identifier is not repeated', (
    tester,
  ) async {
    await pump(
      tester,
      alias: null,
      device: const DeviceIdentity(
        id: testDeviceId,
        publicId: testPublicId,
        name: testPublicId,
        isActive: true,
      ),
    );
    expect(find.text(testPublicId), findsOneWidget);
    expect(find.text('NOMBRE ADMINISTRATIVO'), findsNothing);
    expect(find.text('Sin nombre'), findsOneWidget);
    expect(find.text('Agregar'), findsOneWidget);
  });

  testWidgets('saves what is written and shows the answer', (tester) async {
    await pump(tester, alias: null);
    await tap(tester, edit);
    expect(find.textContaining(DeviceNameSection.help), findsOneWidget);
    expect(remove, findsNothing);
    await tester.enterText(field, ' Balanza Planta Norte ');
    await tester.pump();
    expect(find.text('20/60'), findsOneWidget);
    await tap(tester, save);

    expect(repository.saves, ['Balanza Planta Norte']);
    expect(find.text('Balanza Planta Norte'), findsOneWidget);
    expect(find.text('Nombre guardado.'), findsOneWidget);
    expect(field, findsNothing);
  });

  testWidgets('removes it', (tester) async {
    await pump(tester);
    await tap(tester, edit);
    await tap(tester, remove);
    expect(repository.saves, [null]);
    expect(find.text('Sin nombre'), findsOneWidget);
    expect(find.text('Nombre quitado.'), findsOneWidget);
  });

  testWidgets('opens with what an admin changed', (tester) async {
    await pump(tester);
    repository.device = testIdentity.withAlias('Sur');
    await tap(tester, edit);
    expect(tester.widget<TextField>(field).controller!.text, 'Sur');
    await tap(tester, cancel);
    expect(find.text('Sur'), findsOneWidget);
  });

  testWidgets('says what is wrong with the text and does not send it', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, edit);
    await tester.enterText(field, 'a' * 61);
    await tester.pumpAndSettle();
    expect(find.text('Puede tener hasta 60 caracteres.'), findsOneWidget);
    expect(find.text('61/60'), findsOneWidget);
    expect(enabled(tester, save), isFalse);

    await tester.enterText(field, '👨\u200D👩');
    await tester.pumpAndSettle();
    expect(find.textContaining('un carácter que no se puede'), findsOneWidget);
    expect(enabled(tester, save), isFalse);
  });

  testWidgets('a double tap sends once, and saving locks the form', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, edit);
    await tester.enterText(field, 'Sur');
    await tester.pump();
    repository.saveGate = Completer();
    await tester.tap(save);
    await tester.tap(save);
    await tester.pump();
    await tester.pump();
    expect(find.text('Guardando...'), findsOneWidget);
    expect(enabled(tester, save), isFalse);
    expect(enabled(tester, cancel), isFalse);
    expect(tester.widget<TextField>(field).readOnly, isTrue);
    repository.saveGate!.complete();
    await tester.pumpAndSettle();
    expect(repository.saves, ['Sur']);
  });

  testWidgets('a rate limit says how long, keeps the text and unlocks', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, edit);
    repository.saveQueue.add(
      const DeviceAliasRateLimited(Duration(seconds: 6)),
    );
    await tester.enterText(field, 'Sur');
    await tester.pump();
    await tap(tester, save);
    expect(find.textContaining('en 6 segundos'), findsOneWidget);
    expect(find.text('Sur'), findsOneWidget);
    expect(enabled(tester, save), isFalse);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(find.textContaining('en 6 segundos'), findsNothing);
    expect(enabled(tester, save), isTrue);
  });

  testWidgets('a save without an answer says it can still arrive, and a '
      'reconnection finds out', (tester) async {
    await pump(tester);
    await tap(tester, edit);
    repository
      ..saveQueue.add(const DeviceAliasUnanswered())
      ..readResult = const Err(NetworkFailure());
    await tester.enterText(field, 'Sur');
    await tester.pump();
    await tap(tester, save);
    expect(
      find.textContaining('No se pudo confirmar si el cambio'),
      findsOneWidget,
    );
    expect(find.textContaining('podría llegar más tarde'), findsOneWidget);
    expect(find.text('Nombre guardado.'), findsNothing);
    expect(find.text('Sur'), findsOneWidget);

    repository
      ..readResult = null
      ..device = testIdentity.withAlias('Sur');
    realtime.add(const DeviceRealtimeStartRequested());
    await tester.pumpAndSettle();
    client.push(const RealtimeConnected());
    await tester.pumpAndSettle();
    expect(find.text('Nombre guardado.'), findsOneWidget);
    expect(repository.saves, ['Sur']);
  });

  testWidgets('what is written survives turning the tablet, both ways', (
    tester,
  ) async {
    const portrait = Size(774, 1238);
    const landscape = Size(1238, 774);
    turn(tester, portrait);
    await pump(tester);
    await tap(tester, edit);
    await tester.enterText(field, 'Balanza a medio escribir');
    await tester.pump();

    for (final size in [landscape, portrait]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.text('Balanza a medio escribir'), findsOneWidget);
    }
    await tap(tester, save);
    expect(repository.saves, ['Balanza a medio escribir']);
  });

  testWidgets('fits small screens and large text without overflowing', (
    tester,
  ) async {
    for (final (size, scale) in [
      (const Size(360, 640), 1.0),
      (const Size(640, 360), 1.0),
      (const Size(360, 640), 2.0),
      (const Size(1238, 774), 2.0),
    ]) {
      turn(tester, size, textScale: scale);
      await pump(tester, alias: 'M' * 60);
      expect(tester.takeException(), isNull, reason: '$size x$scale');
      await tap(tester, edit);
      repository
        ..saveQueue.add(const DeviceAliasUnanswered())
        ..device = testIdentity.withAlias('W' * 60);
      await tap(tester, save);
      expect(find.textContaining('no respondió al guardar'), findsOneWidget);
      await tester.enterText(field, 'M' * 61);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$size x$scale');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a screen reader gets names, labels and announcements', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pump(tester);
    expect(find.bySemanticsLabel('Nombre de la tablet\nNorte'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Editar el nombre de la tablet'),
      findsOneWidget,
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tap(tester, edit);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    expect(
      find.bySemanticsLabel(RegExp('5 de 60 caracteres')),
      findsOneWidget,
    );

    await tap(tester, save);
    expect(
      tester.getSemantics(find.text('Nombre guardado.')),
      isSemantics(label: 'Nombre guardado.', isLiveRegion: true),
    );
    handle.dispose();
  });
}
