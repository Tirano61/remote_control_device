import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/widgets/brand_logo.dart';
import 'package:remote_control_device/features/remote_session/presentation/bloc/remote_session/remote_session_bloc.dart';
import 'package:remote_control_device/features/remote_session/presentation/widgets/remote_session_panel.dart';
import 'package:remote_control_device/features/support/presentation/widgets/support_panel.dart';

/// The operational screen: who this device is, whether it is reachable, and the
/// assistance flow.
///
/// Only public information is rendered — never the `deviceSecret`, the Device
/// JWT, or any identifier used as proof of anything.
class ReadyPage extends StatelessWidget {
  const ReadyPage({required this.device, super.key});

  final DeviceIdentity device;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: BrandLogoLayout(
              child: ConstrainedBox(
                // 420 wide with the padding, as before the logo.
                constraints: const BoxConstraints(maxWidth: 420 - 2 * 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'ASISTENCIA REMOTA',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 32),
                    _Field(label: 'Dispositivo', value: device.publicId),
                    const SizedBox(height: 20),
                    _Field(label: 'Nombre', value: device.name),
                    const SizedBox(height: 20),
                    const _ConnectionField(),
                    const SizedBox(height: 28),
                    const Divider(),
                    const SizedBox(height: 20),
                    const _AssistanceSection(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Chooses which half of the assistance flow the user is looking at.
///
/// A live remote session wins over the support request, and it wins on purpose:
/// the two are closed in a single backend transaction, so there is a moment
/// after either side ends the assistance in which one of the two reads is still
/// the old one. Letting the session decide means the screen never offers
/// "request assistance" while a technician is connected — the error that would
/// actually matter. The opposite staleness is harmless: a session that has just
/// ended drops straight to the support panel, which is re-read immediately
/// afterwards.
///
/// This is also why the composition lives in the page rather than inside either
/// panel: neither feature has to know the other exists.
class _AssistanceSection extends StatelessWidget {
  const _AssistanceSection();

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<RemoteSessionBloc, RemoteSessionState>(
      builder: (context, state) => switch (state) {
        RemoteSessionLive() => RemoteSessionPanel(state: state),
        // Ended by the user here, whether or not the server has confirmed it.
        // Not the support panel: until the server records the close, its
        // request is still ACCEPTED and a new one could not be made anyway.
        RemoteSessionEndedLocally() => RemoteSessionEndedPanel(state: state),
        // Closed by the technician or by the backend: already let go here.
        RemoteSessionClosedRemotely() => RemoteSessionClosedRemotelyPanel(
          state: state,
        ),
        // Unknown is not the same as none: while it is unknown whether a
        // technician is connected, the screen says so and offers to ask again
        // rather than offering to request assistance.
        RemoteSessionUnavailable(:final failure) =>
          RemoteSessionUnavailablePanel(failure: failure),
        // No session, after one closed from the other side: say who closed it
        // above what the user can act on now.
        RemoteSessionIdle(:final lastClosure?) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RemoteSessionClosureNote(endedBy: lastClosure),
            const SupportPanel(),
          ],
        ),
        // No session, after one that ended during a loss of connection: say
        // it was the connection, never that anybody pressed FINALIZAR.
        RemoteSessionIdle(interrupted: true) => const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [RemoteSessionClosureNote.interrupted(), SupportPanel()],
        ),
        // No session, or not asked yet: the support request is what the user
        // can act on.
        _ => const SupportPanel(),
      },
    );
  }
}

/// Realtime channel state, in the plainest words available.
///
/// The distinction the user needs is "can the technician reach me right now",
/// so the five internal states collapse into four sentences. Nothing technical
/// crosses this boundary: no error code, no exception, and never a hint that
/// the reason was an expired token.
class _ConnectionField extends StatelessWidget {
  const _ConnectionField();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return BlocBuilder<DeviceRealtimeBloc, DeviceRealtimeState>(
      builder: (context, state) {
        final (label, connected) = switch (state) {
          DeviceRealtimeConnected() => ('Conectado', true),
          DeviceRealtimeConnecting() => ('Conectando...', false),
          // The socket may still be open, but nothing proves the backend can
          // reach the tablet: to the user it is the same as a lost
          // connection being recovered.
          DeviceRealtimeReconnecting() ||
          DeviceRealtimeHeartbeatOverdue() => ('Reconectando...', false),
          DeviceRealtimeDisconnected() ||
          DeviceRealtimeConnectionError() => ('Sin conexión', false),
        };

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'CONEXIÓN',
              style: theme.textTheme.labelSmall?.copyWith(
                letterSpacing: 1.2,
                color: theme.colorScheme.outline,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 12,
                  color: connected
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outline,
                ),
                const SizedBox(width: 8),
                Text(label, style: theme.textTheme.titleMedium),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(
            letterSpacing: 1.2,
            color: theme.colorScheme.outline,
          ),
        ),
        const SizedBox(height: 4),
        Text(value, style: theme.textTheme.headlineSmall),
      ],
    );
  }
}
