import 'dart:async';

import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/webrtc/data/datasources/ice_configuration_remote_data_source.dart';
import 'package:remote_control_device/features/webrtc/data/network/ice_configuration_rate_limit.dart';
import 'package:remote_control_device/features/webrtc/domain/entities/ice_configuration_answer.dart';
import 'package:remote_control_device/features/webrtc/domain/repositories/ice_configuration_repository.dart';

/// Asks through the same [AuthenticatedDeviceRequest] as every other
/// device-authenticated call: an expired Device JWT costs one shared renewal
/// and one repeat, and a refused credential ends where it always ends.
///
/// Like diagnostics, a request only counts under the authorisation it started
/// under. The token store's `epoch` moves every time authorisation is withdrawn
/// (a refusal, a stop, a new enrollment). If it moved, nothing more is sent,
/// and an answer that was already on its way is thrown away: those credentials
/// were issued to an identity this tablet no longer uses.
class IceConfigurationRepositoryImpl implements IceConfigurationRepository {
  const IceConfigurationRepositoryImpl({
    required IceConfigurationRemoteDataSource remoteDataSource,
    required AuthenticatedDeviceRequest authenticatedRequest,
    required DeviceTokenStore tokenStore,
  }) : _remoteDataSource = remoteDataSource,
       _authenticatedRequest = authenticatedRequest,
       _tokenStore = tokenStore;

  final IceConfigurationRemoteDataSource _remoteDataSource;
  final AuthenticatedDeviceRequest _authenticatedRequest;
  final DeviceTokenStore _tokenStore;

  @override
  Future<IceConfigurationAnswer> request(
    String remoteSessionId, {
    required Future<void> abandoned,
  }) async {
    final epoch = _tokenStore.epoch;
    bool authorised() => _tokenStore.hasToken && _tokenStore.epoch == epoch;

    // One token for the request and its repeat, so that a repeat due after the
    // request was abandoned is never sent.
    final cancelToken = CancelToken();
    unawaited(abandoned.then((_) => cancelToken.cancel()));

    try {
      final model = await _authenticatedRequest.run(() {
        if (!authorised()) throw const _AuthorisationWithdrawn();
        return _remoteDataSource.fetch(
          remoteSessionId,
          cancelToken: cancelToken,
        );
      });
      if (!authorised()) return const IceConfigurationWithdrawn();
      return IceConfigurationIssued(model.toEntity(remoteSessionId));
    } on _AuthorisationWithdrawn {
      return const IceConfigurationWithdrawn();
    } on IceConfigurationRateLimitedException catch (limit) {
      return IceConfigurationUnavailable(retryAfter: limit.retryAfter);
    } on ApiException catch (exception) {
      return _answerOf(exception);
    }
  }

  static IceConfigurationAnswer _answerOf(ApiException exception) =>
      switch (exception) {
        // Neither the request nor the renewal it needed reached a conclusion.
        NetworkApiException() ||
        TokenRenewalApiException() => const IceConfigurationUnavailable(),
        // The backend never redirects: something in front of it answered.
        UnexpectedRedirectApiException() => const IceConfigurationUnavailable(),
        UnauthorizedApiException() => const IceConfigurationRefused(
          IceConfigurationRefusal.unauthorized,
        ),
        DeviceCredentialRejectedApiException() => const IceConfigurationRefused(
          IceConfigurationRefusal.credentialRejected,
        ),
        BadRequestApiException() => const IceConfigurationRefused(
          IceConfigurationRefusal.rejected,
        ),
        NotFoundApiException() => const IceConfigurationRefused(
          IceConfigurationRefusal.notFound,
        ),
        ConflictApiException() => const IceConfigurationRefused(
          IceConfigurationRefusal.sessionClosed,
        ),
        // No status: a `200` whose body is not the documented one.
        ServerApiException(statusCode: null) =>
          const IceConfigurationMalformed(),
        ServerApiException(:final statusCode?)
            when statusCode >= 500 || statusCode == 408 || statusCode == 429 =>
          const IceConfigurationUnavailable(),
        ServerApiException(statusCode: 403) => const IceConfigurationRefused(
          IceConfigurationRefusal.forbidden,
        ),
        ServerApiException() => const IceConfigurationRefused(
          IceConfigurationRefusal.rejected,
        ),
      };
}

/// Thrown inside the request closure — before anything is sent — when the
/// authorisation the request started under is gone. Never leaves this file.
final class _AuthorisationWithdrawn implements Exception {
  const _AuthorisationWithdrawn();
}
