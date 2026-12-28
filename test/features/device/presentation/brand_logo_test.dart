import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/application_inventory/presentation/application_inventory_notice.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/enroll_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/presentation/bloc/enrollment/enrollment_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/pages/enrollment_page.dart';
import 'package:remote_control_device/features/device/presentation/pages/ready_page.dart';
import 'package:remote_control_device/features/device/presentation/widgets/brand_logo.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';
import 'package:remote_control_device/features/support/domain/usecases/accept_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/cancel_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/load_current_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/reject_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/request_support.dart';
import 'package:remote_control_device/features/support/presentation/bloc/support/support_bloc.dart';
import 'package:remote_control_device/features/support/presentation/widgets/support_panel.dart';

import '../../../fakes/device_alias_fakes.dart';
import '../../../fakes/device_fakes.dart';
import '../../../fakes/realtime_fakes.dart';
import '../../../fakes/remote_session_fakes.dart';
import '../../../fakes/support_fakes.dart';

/// A screen the logo has to fit, in physical pixels, with the system bars it
/// leaves room for.
class _Screen {
  const _Screen(this.name, this.physicalSize, this.devicePixelRatio);

  final String name;
  final Size physicalSize;
  final double devicePixelRatio;

  /// In logical pixels. The navigation bar is the taller one, with buttons.
  static const double statusBar = 24;
  static const double navigationBar = 48;

  Size get logicalSize => physicalSize / devicePixelRatio;

  /// What the page can draw on, below the status bar and above the
  /// navigation bar.
  Rect get visibleArea => Rect.fromLTRB(
    0,
    statusBar,
    logicalSize.width,
    logicalSize.height - navigationBar,
  );

  void applyTo(WidgetTester tester) {
    tester.view
      ..physicalSize = physicalSize
      ..devicePixelRatio = devicePixelRatio
      ..padding = FakeViewPadding(
        top: statusBar * devicePixelRatio,
        bottom: navigationBar * devicePixelRatio,
      );
    addTearDown(tester.view.reset);
  }
}

// The T10A: 1200 x 1920 px at 248 dpi, that is 774 x 1239 dp.
const _t10aPortrait = _Screen('T10A portrait', Size(1200, 1920), 1.55);
const _t10aLandscape = _Screen('T10A landscape', Size(1920, 1200), 1.55);
const _phonePortrait = _Screen('phone portrait', Size(1080, 2340), 2.75);
const _phoneLandscape = _Screen('phone landscape', Size(2340, 1080), 2.75);

const _screens = [
  _t10aPortrait,
  _t10aLandscape,
  _phonePortrait,
  _phoneLandscape,
];

void main() {
  final logoImage = find.descendant(
    of: find.byType(BrandLogo),
    matching: find.byType(Image),
  );

  Future<void> pumpEnrollmentPage(WidgetTester tester) async {
    await tester.pumpWidget(
      BlocProvider(
        create: (_) => EnrollmentBloc(
          enrollDevice: EnrollDevice(
            repository: FakeDeviceEnrollmentRepository(),
            credentialsStorage: FakeDeviceCredentialsStorage(),
            deviceInfoProvider: FakeDeviceInfoProvider(),
          ),
        ),
        child: const MaterialApp(home: EnrollmentPage()),
      ),
    );
    await tester.pump();
  }

  /// The main screen of an enrolled device with no assistance under way, the
  /// one it spends most of its time on.
  Future<void> pumpReadyPage(WidgetTester tester) async {
    final storage = FakeDeviceCredentialsStorage(testCredentials);
    final realtimeBloc = DeviceRealtimeBloc(
      client: FakeDeviceRealtimeClient(),
      tokenStore: InMemoryDeviceTokenStore()..save(testDeviceJwt),
      renewDeviceToken: RenewDeviceToken(
        loadDeviceCredentials: LoadDeviceCredentials(storage),
        authenticateDevice: AuthenticateDevice(FakeDeviceAuthRepository()),
      ),
    );
    final supportRepository = FakeSupportRepository();
    final supportBloc = SupportBloc(
      requestSupport: RequestSupport(supportRepository),
      loadCurrentSupportRequest: LoadCurrentSupportRequest(supportRepository),
      acceptSupportRequest: AcceptSupportRequest(supportRepository),
      rejectSupportRequest: RejectSupportRequest(supportRepository),
      cancelSupportRequest: CancelSupportRequest(supportRepository),
    );
    final remoteSessionRepository = FakeRemoteSessionRepository();
    final remoteSessionBloc = RemoteSessionBloc(
      loadCurrentRemoteSession: LoadCurrentRemoteSession(
        remoteSessionRepository,
      ),
      closeRemoteSession: CloseRemoteSession(remoteSessionRepository),
      endedSessionStore: FakeEndedRemoteSessionStore(),
    );
    addTearDown(() async {
      await realtimeBloc.close();
      await supportBloc.close();
      await remoteSessionBloc.close();
    });

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<DeviceRealtimeBloc>.value(value: realtimeBloc),
          BlocProvider<SupportBloc>.value(value: supportBloc),
          BlocProvider<RemoteSessionBloc>.value(value: remoteSessionBloc),
        ],
        child: withAliasBloc(const MaterialApp(home: ReadyPage())),
      ),
    );
    supportBloc.add(const SupportSyncRequested());
    remoteSessionBloc.add(const RemoteSessionSyncRequested());
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
  }

  /// The logo is the corporate file, whole, undistorted, sized for [screen]
  /// and fully on screen: above the content in portrait, beside it in
  /// landscape.
  void expectLogoOn(WidgetTester tester, _Screen screen) {
    expect(tester.takeException(), isNull, reason: 'layout of ${screen.name}');
    expect(logoImage, findsOneWidget);

    final image = tester.widget<Image>(logoImage);
    expect(
      (image.image as ResizeImage).imageProvider,
      const AssetImage(BrandLogo.assetName),
    );
    // Contained, never filled or covered: no distortion and no cropping.
    expect(image.fit, BoxFit.contain);

    final logo = tester.getRect(logoImage);
    final dimension = BrandLogo.dimensionFor(screen.logicalSize);
    expect(logo.width, moreOrLessEquals(dimension), reason: screen.name);
    expect(logo.height, moreOrLessEquals(dimension), reason: screen.name);
    expect(
      dimension,
      inInclusiveRange(BrandLogo.minDimension, BrandLogo.maxDimension),
    );
    expect(
      screen.visibleArea.intersect(logo),
      logo,
      reason: 'the logo is cut on ${screen.name}',
    );
    // The title spans the content's width, at its top.
    final title = tester.getRect(find.text('ASISTENCIA REMOTA'));
    if (screen.logicalSize.width > screen.logicalSize.height) {
      // Beside, where it takes none of the content's height.
      expect(logo.right, lessThanOrEqualTo(title.left), reason: screen.name);
      expect(logo.top, greaterThanOrEqualTo(title.top), reason: screen.name);
    } else {
      expect(logo.bottom, lessThanOrEqualTo(title.top), reason: screen.name);
      expect(logo.center.dx, moreOrLessEquals(title.center.dx));
    }
  }

  test('the logo is bundled, and the launcher artwork is not', () async {
    TestWidgetsFlutterBinding.ensureInitialized();

    final logo = await rootBundle.load(BrandLogo.assetName);
    expect(logo.lengthInBytes, greaterThan(0));
    // The launcher icon is made into Android resources; as a Flutter asset it
    // would only be dead weight in the APK.
    // Future.sync: a missing asset may be refused before any future exists.
    await expectLater(
      Future.sync(() => rootBundle.load('assets/icon/icon.png')),
      throwsA(isA<FlutterError>()),
    );
  });

  test('the logo keeps its size when the screen turns', () {
    expect(
      BrandLogo.dimensionFor(_t10aPortrait.logicalSize),
      BrandLogo.dimensionFor(_t10aLandscape.logicalSize),
    );
    // A fifth of the T10A's 774 dp: big enough to read on a 10-inch tablet.
    expect(
      BrandLogo.dimensionFor(_t10aPortrait.logicalSize),
      moreOrLessEquals(1200 / 1.55 / 5),
    );
  });

  group('activation screen', () {
    for (final screen in _screens) {
      testWidgets('shows the logo on a ${screen.name}', (tester) async {
        screen.applyTo(tester);
        await pumpEnrollmentPage(tester);

        expectLogoOn(tester, screen);
      });
    }

    testWidgets('fits a T10A in both orientations without scrolling', (
      tester,
    ) async {
      for (final screen in [_t10aPortrait, _t10aLandscape]) {
        screen.applyTo(tester);
        await pumpEnrollmentPage(tester);

        expect(
          screen.visibleArea.intersect(tester.getRect(find.text('Activar'))),
          tester.getRect(find.text('Activar')),
          reason: screen.name,
        );
      }
    });
  });

  group('main screen', () {
    for (final screen in _screens) {
      testWidgets('shows the logo on a ${screen.name}', (tester) async {
        screen.applyTo(tester);
        await pumpReadyPage(tester);

        expectLogoOn(tester, screen);
      });
    }

    testWidgets('fits a T10A in both orientations without scrolling', (
      tester,
    ) async {
      final requestButton = find.byKey(SupportPanel.requestButtonKey);
      for (final screen in [_t10aPortrait, _t10aLandscape]) {
        screen.applyTo(tester);
        await pumpReadyPage(tester);

        // Not connected yet, so the note under the button is there too.
        expect(find.textContaining('Conectando al servicio'), findsOneWidget);
        expect(
          screen.visibleArea.intersect(tester.getRect(requestButton)),
          tester.getRect(requestButton),
          reason: screen.name,
        );
      }
    });
  });

  testWidgets('the notice about the applications that are checked is whole on '
      'a T10A, in both screens and orientations', (tester) async {
    final notice = find.text(ApplicationInventoryNotice.text);
    for (final screen in [_t10aPortrait, _t10aLandscape]) {
      for (final pump in [pumpEnrollmentPage, pumpReadyPage]) {
        screen.applyTo(tester);
        await pump(tester);
        expect(
          screen.visibleArea.intersect(tester.getRect(notice)),
          tester.getRect(notice),
          reason: screen.name,
        );
      }
    }
  });
}
