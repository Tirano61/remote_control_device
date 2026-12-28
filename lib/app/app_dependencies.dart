import 'dart:developer' as developer;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:remote_control_device/core/async/android_elapsed_realtime_clock.dart';
import 'package:remote_control_device/core/async/monotonic_clock.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/session/device_credential_revocation.dart';
import 'package:remote_control_device/core/session/device_login_events.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/application_inventory/data/datasources/device_applications_remote_data_source.dart';
import 'package:remote_control_device/features/application_inventory/data/platform/method_channel_installed_applications.dart';
import 'package:remote_control_device/features/application_inventory/data/repositories/device_applications_repository_impl.dart';
import 'package:remote_control_device/features/application_inventory/domain/repositories/device_applications_repository.dart';
import 'package:remote_control_device/features/application_inventory/domain/services/installed_applications.dart';
import 'package:remote_control_device/features/device/data/datasources/device_alias_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/datasources/device_enrollment_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/datasources/platform_device_info_provider.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/device_alias_repository_impl.dart';
import 'package:remote_control_device/features/device/data/repositories/device_auth_repository_impl.dart';
import 'package:remote_control_device/features/device/data/realtime/event_channel_network_availability_monitor.dart';
import 'package:remote_control_device/features/device/data/realtime/socket_io_device_realtime_client.dart';
import 'package:remote_control_device/features/device/data/repositories/device_enrollment_repository_impl.dart';
import 'package:remote_control_device/features/device/data/storage/secure_device_credentials_storage.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_channel.dart';
import 'package:remote_control_device/features/device/domain/realtime/device_realtime_client.dart';
import 'package:remote_control_device/features/device/domain/realtime/network_availability.dart';
import 'package:remote_control_device/features/device/domain/repositories/device_auth_repository.dart';
import 'package:remote_control_device/features/device/domain/repositories/device_enrollment_repository.dart';
import 'package:remote_control_device/features/device/domain/services/device_info_provider.dart';
import 'package:remote_control_device/features/device/domain/storage/device_credentials_storage.dart';
import 'package:remote_control_device/features/device/domain/usecases/authenticate_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/check_device_status.dart';
import 'package:remote_control_device/features/device/domain/usecases/enroll_device.dart';
import 'package:remote_control_device/features/device/domain/usecases/load_device_credentials.dart';
import 'package:remote_control_device/features/device/domain/usecases/read_device_identity.dart';
import 'package:remote_control_device/features/device/domain/usecases/renew_device_token.dart';
import 'package:remote_control_device/features/device/domain/usecases/save_device_alias.dart';
import 'package:remote_control_device/features/device/domain/usecases/suspend_device_authorization.dart';
import 'package:remote_control_device/features/diagnostics/data/datasources/device_diagnostics_remote_data_source.dart';
import 'package:remote_control_device/features/diagnostics/data/platform/event_channel_battery_monitor.dart';
import 'package:remote_control_device/features/diagnostics/data/platform/package_info_app_build_source.dart';
import 'package:remote_control_device/features/diagnostics/data/repositories/device_diagnostics_repository_impl.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/app_build_source.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/battery_monitor.dart';
import 'package:remote_control_device/features/diagnostics/domain/usecases/publish_device_diagnostics.dart';
import 'package:remote_control_device/features/remote_control/data/method_channel_remote_control_accessibility_client.dart';
import 'package:remote_control_device/features/remote_control/domain/remote_control_accessibility_client.dart';
import 'package:remote_control_device/features/remote_session/data/datasources/remote_session_remote_data_source.dart';
import 'package:remote_control_device/features/screen_capture/data/flutter_webrtc_screen_media.dart';
import 'package:remote_control_device/features/screen_capture/data/media_projection_screen_capture_client.dart';
import 'package:remote_control_device/features/screen_capture/data/method_channel_media_projection_service.dart';
import 'package:remote_control_device/features/screen_capture/domain/screen_capture_client.dart';
import 'package:remote_control_device/features/remote_session/data/repositories/remote_session_repository_impl.dart';
import 'package:remote_control_device/features/remote_session/data/storage/secure_ended_remote_session_store.dart';
import 'package:remote_control_device/features/remote_session/domain/repositories/remote_session_repository.dart';
import 'package:remote_control_device/features/remote_session/domain/storage/ended_remote_session_store.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/close_remote_session.dart';
import 'package:remote_control_device/features/remote_session/domain/usecases/load_current_remote_session.dart';
import 'package:remote_control_device/features/support/data/datasources/support_remote_data_source.dart';
import 'package:remote_control_device/features/support/data/repositories/support_repository_impl.dart';
import 'package:remote_control_device/features/support/domain/repositories/support_repository.dart';
import 'package:remote_control_device/features/support/domain/usecases/accept_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/cancel_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/load_current_support_request.dart';
import 'package:remote_control_device/features/support/domain/usecases/reject_support_request.dart';
import 'package:remote_control_device/features/signaling/domain/signaling_client.dart';
import 'package:remote_control_device/features/webrtc/data/datasources/ice_configuration_remote_data_source.dart';
import 'package:remote_control_device/features/webrtc/data/flutter_webrtc_peer_connection_factory.dart';
import 'package:remote_control_device/features/webrtc/data/repositories/ice_configuration_repository_impl.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/webrtc_ice_configuration.dart';
import 'package:remote_control_device/features/webrtc/domain/ice_configuration_source.dart';
import 'package:remote_control_device/features/webrtc/domain/remote_session_ice_configurations.dart';
import 'package:remote_control_device/features/webrtc/domain/webrtc_peer_client.dart';
import 'package:remote_control_device/features/support/domain/usecases/request_support.dart';

/// Composition root. Wiring lives here so that no layer has to reach for a
/// global service locator, and so tests can build the same graph with fakes.
class AppDependencies {
  AppDependencies._({
    required this.config,
    required this.tokenStore,
    required this.credentialsStorage,
    required this.credentialRevocation,
    required this.enrollDevice,
    required this.loadDeviceCredentials,
    required this.suspendDeviceAuthorization,
    required this.authenticateDevice,
    required this.checkDeviceStatus,
    required this.readDeviceIdentity,
    required this.saveDeviceAlias,
    required this.renewDeviceToken,
    required this.realtimeChannel,
    required this.requestSupport,
    required this.loadCurrentSupportRequest,
    required this.acceptSupportRequest,
    required this.rejectSupportRequest,
    required this.cancelSupportRequest,
    required this.loadCurrentRemoteSession,
    required this.closeRemoteSession,
    required this.endedRemoteSessionStore,
    required this.peerConnectionFactory,
    required this.iceConfigurations,
    required this.screenCaptureClient,
    required this.remoteControlAccessibility,
    required this.networkMonitor,
    required this.loginEvents,
    required this.publishDeviceDiagnostics,
    required this.batteryMonitor,
    required this.installedApplications,
    required this.deviceApplicationsRepository,
  });

  /// [config] has no default: which backend this installation talks to is
  /// decided, and checked, before anything is built (`main.dart`).
  factory AppDependencies.bootstrap({
    required AppConfig config,
    DeviceCredentialsStorage? credentialsStorage,
    EndedRemoteSessionStore? endedRemoteSessionStore,
    DeviceInfoProvider? deviceInfoProvider,
    DeviceRealtimeChannel? realtimeChannel,
    WebRtcPeerConnectionFactory? peerConnectionFactory,
    IceConfigurationSource? iceConfigurations,
    ScreenCaptureClient? screenCaptureClient,
    RemoteControlAccessibilityClient? remoteControlAccessibility,
    NetworkAvailabilityMonitor? networkMonitor,
    BatteryMonitor? batteryMonitor,
    AppBuildSource? appBuildSource,
    InstalledApplications? installedApplications,
  }) {
    final tokenStore = InMemoryDeviceTokenStore();
    final apiClient = ApiClient(config: config, tokenStore: tokenStore);
    final credentialRevocation = DeviceCredentialRevocation();
    final loginEvents = DeviceLoginEvents();

    final storage =
        credentialsStorage ?? const SecureDeviceCredentialsStorage();
    final infoProvider = deviceInfoProvider ?? PlatformDeviceInfoProvider();

    final DeviceEnrollmentRepository enrollmentRepository =
        DeviceEnrollmentRepositoryImpl(
          DeviceEnrollmentRemoteDataSourceImpl(apiClient),
        );
    final DeviceAuthRepository authRepository = DeviceAuthRepositoryImpl(
      remoteDataSource: DeviceAuthRemoteDataSourceImpl(apiClient),
      tokenStore: tokenStore,
      loginEvents: loginEvents,
    );

    final loadDeviceCredentials = LoadDeviceCredentials(storage);
    final authenticateDevice = AuthenticateDevice(authRepository);
    final renewDeviceToken = RenewDeviceToken(
      loadDeviceCredentials: loadDeviceCredentials,
      authenticateDevice: authenticateDevice,
    );

    // The same renewal the realtime layer uses, reached from the HTTP side.
    final authenticatedRequest = AuthenticatedDeviceRequest(
      renewDeviceToken: renewDeviceToken,
      revocation: credentialRevocation,
    );
    // One [AuthenticatedDeviceRequest] for every feature, so that several
    // endpoints hitting an expired Device JWT at the same moment share a single
    // login instead of starting one each.
    final SupportRepository supportRepository = SupportRepositoryImpl(
      remoteDataSource: SupportRemoteDataSourceImpl(apiClient),
      authenticatedRequest: authenticatedRequest,
    );
    final RemoteSessionRepository remoteSessionRepository =
        RemoteSessionRepositoryImpl(
          remoteDataSource: RemoteSessionRemoteDataSourceImpl(apiClient),
          authenticatedRequest: authenticatedRequest,
        );
    final diagnosticsRepository = DeviceDiagnosticsRepositoryImpl(
      remoteDataSource: DeviceDiagnosticsRemoteDataSourceImpl(apiClient),
      authenticatedRequest: authenticatedRequest,
      tokenStore: tokenStore,
    );

    final aliasRepository = DeviceAliasRepositoryImpl(
      aliasDataSource: DeviceAliasRemoteDataSourceImpl(apiClient),
      authDataSource: DeviceAuthRemoteDataSourceImpl(apiClient),
      authenticatedRequest: authenticatedRequest,
      tokenStore: tokenStore,
    );

    return AppDependencies._(
      config: config,
      tokenStore: tokenStore,
      credentialsStorage: storage,
      credentialRevocation: credentialRevocation,
      enrollDevice: EnrollDevice(
        repository: enrollmentRepository,
        credentialsStorage: storage,
        deviceInfoProvider: infoProvider,
      ),
      loadDeviceCredentials: loadDeviceCredentials,
      suspendDeviceAuthorization: SuspendDeviceAuthorization(authRepository),
      authenticateDevice: authenticateDevice,
      checkDeviceStatus: CheckDeviceStatus(authRepository),
      readDeviceIdentity: ReadDeviceIdentity(aliasRepository),
      saveDeviceAlias: SaveDeviceAlias(aliasRepository),
      renewDeviceToken: renewDeviceToken,
      // Constructing it opens nothing: the socket is only built on connect().
      realtimeChannel:
          realtimeChannel ??
          SocketIoDeviceRealtimeClient(config: config),
      requestSupport: RequestSupport(supportRepository),
      loadCurrentSupportRequest: LoadCurrentSupportRequest(supportRepository),
      acceptSupportRequest: AcceptSupportRequest(supportRepository),
      rejectSupportRequest: RejectSupportRequest(supportRepository),
      cancelSupportRequest: CancelSupportRequest(supportRepository),
      loadCurrentRemoteSession: LoadCurrentRemoteSession(
        remoteSessionRepository,
      ),
      closeRemoteSession: CloseRemoteSession(remoteSessionRepository),
      endedRemoteSessionStore:
          endedRemoteSessionStore ?? const SecureEndedRemoteSessionStore(),
      // Constructing it opens nothing either: no peer connection exists until
      // an offer arrives.
      peerConnectionFactory:
          peerConnectionFactory ?? const FlutterWebRtcPeerConnectionFactory(),
      iceConfigurations:
          iceConfigurations ??
          RemoteSessionIceConfigurations(
            repository: IceConfigurationRepositoryImpl(
              remoteDataSource: IceConfigurationRemoteDataSourceImpl(apiClient),
              authenticatedRequest: authenticatedRequest,
              tokenStore: tokenStore,
            ),
            tokenStore: tokenStore,
            whenBackendHasNone: WebRtcIceConfiguration.fromStunUrl(
              config.webRtcStunUrl,
            ),
            elapsed: _clockCountingSleep(),
            log: _logIceConfiguration,
          ),
      // And neither does this: building it shows no dialog, starts no service
      // and captures nothing. The screen is asked for at exactly one moment —
      // a valid offer inside a live remote session the user has already
      // accepted — and never at startup, at authentication, when the socket
      // connects, or when a technician is assigned.
      screenCaptureClient:
          screenCaptureClient ??
          MediaProjectionScreenCaptureClient(
            consent: const MethodChannelScreenCaptureConsent(),
            foregroundService:
                const MethodChannelMediaProjectionForegroundService(),
            mediaSource: const FlutterWebRtcScreenMediaSource(),
          ),
      remoteControlAccessibility:
          remoteControlAccessibility ??
          MethodChannelRemoteControlAccessibilityClient(),
      // Android's default-network callback, registered only while the
      // realtime bloc listens. Anywhere else (a unit test on the host) there
      // is nothing to observe, and the transport's own backoff stays in
      // charge.
      networkMonitor:
          networkMonitor ??
          (Platform.isAndroid
              ? EventChannelNetworkAvailabilityMonitor()
              : const SilentNetworkAvailabilityMonitor()),
      loginEvents: loginEvents,
      publishDeviceDiagnostics: PublishDeviceDiagnostics(
        appBuild: appBuildSource ?? PackageInfoAppBuildSource(),
        repository: diagnosticsRepository,
      ),
      // ACTION_BATTERY_CHANGED, watched only while the device session is
      // READY. Nothing to watch anywhere else: diagnostics go without it.
      batteryMonitor:
          batteryMonitor ??
          (Platform.isAndroid
              ? EventChannelBatteryMonitor()
              : const SilentBatteryMonitor()),
      installedApplications:
          installedApplications ??
          (Platform.isAndroid
              ? MethodChannelInstalledApplications()
              : const NoInstalledApplications()),
      deviceApplicationsRepository: DeviceApplicationsRepositoryImpl(
        remoteDataSource: DeviceApplicationsRemoteDataSourceImpl(apiClient),
        authenticatedRequest: authenticatedRequest,
        tokenStore: tokenStore,
      ),
    );
  }

  /// What the age of a TURN credential is measured with. The process clock
  /// stops while the tablet sleeps and the credential does not; off Android,
  /// where there is no such clock, nothing sleeps either.
  static MonotonicClock _clockCountingSleep() {
    final boottime = androidElapsedRealtimeClock();
    if (boottime == null) return systemMonotonicClock;
    return () => Duration(microseconds: boottime() ~/ 1000);
  }

  static void _logIceConfiguration(String message) {
    if (kDebugMode) developer.log(message, name: 'ice');
  }

  final AppConfig config;
  final DeviceTokenStore tokenStore;
  final DeviceCredentialsStorage credentialsStorage;

  /// Where a confirmed rejection of the permanent credential is reported, from
  /// wherever it was discovered. Owned here; closed with the application.
  final DeviceCredentialRevocation credentialRevocation;

  final EnrollDevice enrollDevice;
  final LoadDeviceCredentials loadDeviceCredentials;
  final SuspendDeviceAuthorization suspendDeviceAuthorization;
  final AuthenticateDevice authenticateDevice;
  final CheckDeviceStatus checkDeviceStatus;

  /// The name the user gives this tablet. Neither touches the session: a
  /// failure here withdraws nothing, short of a confirmed rejection of the
  /// credential.
  final ReadDeviceIdentity readDeviceIdentity;
  final SaveDeviceAlias saveDeviceAlias;

  final RenewDeviceToken renewDeviceToken;

  /// The single authenticated `/devices` socket.
  ///
  /// Owned by `DeviceRealtimeBloc`, which disposes it when it closes — so
  /// nothing else may dispose it, `SignalingBloc` included.
  ///
  /// This is the only place that knows the two ports below are one object.
  /// Every consumer is handed the narrow port it needs, which is what keeps the
  /// signaling feature from seeing connection signals and the realtime feature
  /// from seeing SDP.
  final DeviceRealtimeChannel realtimeChannel;

  /// The connection half: is the channel up, and what did it announce.
  DeviceRealtimeClient get realtimeClient => realtimeChannel;

  /// The signaling half: join a remote session, relay `webrtc:*`.
  DeviceSignalingClient get signalingClient => realtimeChannel;

  final RequestSupport requestSupport;
  final LoadCurrentSupportRequest loadCurrentSupportRequest;
  final AcceptSupportRequest acceptSupportRequest;
  final RejectSupportRequest rejectSupportRequest;
  final CancelSupportRequest cancelSupportRequest;

  final LoadCurrentRemoteSession loadCurrentRemoteSession;
  final CloseRemoteSession closeRemoteSession;

  /// The remote session the user ended on this tablet while the backend has
  /// not confirmed it, kept across restarts so that it is never resumed. Holds
  /// one operational id and nothing else.
  final EndedRemoteSessionStore endedRemoteSessionStore;

  /// Builds the peer connection that answers `remote_control_web`. The only
  /// reference to `flutter_webrtc` outside the WebRTC feature's data layer, and
  /// injectable so that tests exercise the negotiation without a native
  /// library no unit test can start.
  final WebRtcPeerConnectionFactory peerConnectionFactory;

  /// The ICE servers of each peer connection, asked of the backend for the
  /// session it belongs to. Holds temporary TURN credentials, in memory only.
  final IceConfigurationSource iceConfigurations;

  /// Android's `MediaProjection`, behind its port.
  ///
  /// Owned here rather than by the WebRTC bloc's factory because its lifetime
  /// is the remote session's, not a peer connection's: one capture is shared
  /// by every negotiation of one assistance session. Injectable for the same
  /// reason as the factory above — a unit test cannot show an Android consent
  /// dialog, let alone answer it.
  final ScreenCaptureClient screenCaptureClient;

  /// Android's `AccessibilityService`, behind its port. Shared by the WebRTC
  /// bloc, which runs commands through it, and by the status line that tells
  /// the user whether it is enabled.
  final RemoteControlAccessibilityClient remoteControlAccessibility;

  /// Android's view of the default network: a hint for the realtime channel
  /// to try again as soon as a network is back, and nothing more. See
  /// `DeviceRealtimeBloc`, "The network coming back".
  final NetworkAvailabilityMonitor networkMonitor;

  /// Every login whose Device JWT was installed, from wherever it happened.
  /// Owned here; closed with the application.
  final DeviceLoginEvents loginEvents;

  /// `POST /device/diagnostics` with what is known right now: the installed
  /// version and build, and the battery reading it is handed. When to call it
  /// is `DiagnosticsReporter`'s decision.
  final PublishDeviceDiagnostics publishDeviceDiagnostics;

  /// Android's battery level and charging state, for diagnostics only.
  final BatteryMonitor batteryMonitor;

  /// The Balanzas Hook applications on this tablet, and `PUT
  /// /device/applications` to report them. When is
  /// `ApplicationInventoryReporter`'s decision.
  final InstalledApplications installedApplications;
  final DeviceApplicationsRepository deviceApplicationsRepository;
}
