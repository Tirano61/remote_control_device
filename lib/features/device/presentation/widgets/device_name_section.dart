import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias.dart';
import 'package:remote_control_device/features/device/presentation/bloc/alias/device_alias_bloc.dart';
import 'package:remote_control_device/features/device/presentation/bloc/realtime/device_realtime_bloc.dart';
import 'package:remote_control_device/features/device/presentation/widgets/brand_logo.dart';
import 'package:remote_control_device/features/device/presentation/widgets/failure_messages.dart';

/// The alias, which the user can change here, and under it the
/// [DeviceGivenNames] when the page has them in the same column.
///
/// The form opens in place rather than in a dialog. A dialog would cover the
/// question of whether to accept a technician, or FINALIZAR, for as long as it
/// stayed open.
class DeviceNameSection extends StatelessWidget {
  const DeviceNameSection({super.key});

  static const Key editButtonKey = Key('device_alias_edit');
  static const Key fieldKey = Key('device_alias_field');
  static const Key saveButtonKey = Key('device_alias_save');
  static const Key removeButtonKey = Key('device_alias_remove');
  static const Key cancelButtonKey = Key('device_alias_cancel');

  static const String help = 'Ayuda al técnico a identificar este dispositivo.';

  @override
  Widget build(BuildContext context) {
    return BlocListener<DeviceRealtimeBloc, DeviceRealtimeState>(
      listenWhen: (previous, current) =>
          previous is! DeviceRealtimeConnected &&
          current is DeviceRealtimeConnected,
      listener: (context, _) => context.read<DeviceAliasBloc>().add(
        const DeviceAliasConnectionRestored(),
      ),
      child: BlocBuilder<DeviceAliasBloc, DeviceAliasState>(
        builder: (context, state) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (state.editor case final editor?)
                _AliasForm(state: state, editor: editor)
              else
                _AliasField(state: state),
              if (!BrandLogoLayout.isBeside(context)) ...[
                const SizedBox(height: 20),
                const DeviceGivenNames(),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// The identifier and the administrative name, which nobody changes here.
///
/// Beside the assistance in landscape, under the logo: a live one leaves no
/// height to spare there before FINALIZAR goes off the screen.
class DeviceGivenNames extends StatelessWidget {
  const DeviceGivenNames({super.key});

  @override
  Widget build(BuildContext context) {
    final device = context.select(
      (DeviceAliasBloc bloc) => bloc.state.device,
    );
    final identifier = _Field(label: 'Dispositivo', value: device.publicId);
    final name = device.administrativeName;
    if (name == null) return identifier;

    final administrative = _Field(
      label: 'Nombre administrativo',
      value: name,
      secondary: true,
    );
    // One line each where there is no room for both: under the logo, and with
    // the text enlarged in the Android settings.
    if (BrandLogoLayout.isBeside(context) ||
        MediaQuery.textScalerOf(context).scale(10) > 13) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [identifier, const SizedBox(height: 20), administrative],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        identifier,
        const SizedBox(width: 24),
        Expanded(child: administrative),
      ],
    );
  }
}

const String _aliasLabel = 'Nombre de la tablet';

class _AliasField extends StatelessWidget {
  const _AliasField({required this.state});

  final DeviceAliasState state;

  @override
  Widget build(BuildContext context) {
    final alias = state.device.alias;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _Field(
                label: _aliasLabel,
                value: alias ?? 'Sin nombre',
                muted: alias == null,
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              key: DeviceNameSection.editButtonKey,
              onPressed: () => context.read<DeviceAliasBloc>().add(
                const DeviceAliasEditRequested(),
              ),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(
                alias == null ? 'Agregar' : 'Editar',
                semanticsLabel: alias == null
                    ? 'Agregar un nombre a la tablet'
                    : 'Editar el nombre de la tablet',
              ),
            ),
          ],
        ),
        if (state.message case final message?) _Message(message),
      ],
    );
  }
}

class _AliasForm extends StatefulWidget {
  const _AliasForm({required this.state, required this.editor});

  final DeviceAliasState state;
  final DeviceAliasEditor editor;

  @override
  State<_AliasForm> createState() => _AliasFormState();
}

class _AliasFormState extends State<_AliasForm> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.editor.draft,
  );

  @override
  void didUpdateWidget(_AliasForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only the current alias arriving while nothing was written yet. Compared
    // with the previous draft, not with the field, which may be ahead.
    final draft = widget.editor.draft;
    if (!widget.editor.touched &&
        draft != oldWidget.editor.draft &&
        draft != _controller.text) {
      _controller.text = draft;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add(DeviceAliasEvent event) =>
      context.read<DeviceAliasBloc>().add(event);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = widget.state;
    final editor = widget.editor;
    final length = DeviceAliasRules.lengthOf(editor.draft);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: DeviceNameSection.fieldKey,
          controller: _controller,
          autofocus: true,
          readOnly: editor.saving,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          onChanged: (text) => _add(DeviceAliasDraftChanged(text)),
          onSubmitted: (_) => _add(const DeviceAliasSaveRequested()),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: _aliasLabel,
            hintText: 'Balanza Planta Norte',
            helperText:
                '${DeviceNameSection.help} Podés dejarlo vacío.',
            helperMaxLines: 4,
            errorText: switch (editor.problem) {
              null => null,
              DeviceAliasProblem.tooLong =>
                'Puede tener hasta ${DeviceAliasRules.maxLength} caracteres.',
              DeviceAliasProblem.unsupportedCharacter =>
                'Tiene un carácter que no se puede guardar, como algunos '
                    'emojis.',
            },
            errorMaxLines: 4,
            // Counted like the backend does, which is not how `maxLength`
            // counts.
            counter: Text(
              '$length/${DeviceAliasRules.maxLength}',
              semanticsLabel:
                  '$length de ${DeviceAliasRules.maxLength} caracteres',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ),
        if (editor.saving)
          const _Status('Guardando...')
        else if (editor.refreshing)
          const _Status('Consultando el nombre actual...'),
        if (state.saveWait case final wait?)
          _Status(
            'Hubo demasiados cambios seguidos y este no se guardó. Vas a poder '
            'guardarlo en ${wait.inSeconds} '
            '${wait.inSeconds == 1 ? 'segundo' : 'segundos'}.',
            isError: true,
          ),
        if (state.message case final message?) _Message(message),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 4,
          children: [
            if (state.device.alias != null)
              TextButton(
                key: DeviceNameSection.removeButtonKey,
                onPressed: state.canRemove
                    ? () => _add(const DeviceAliasRemoveRequested())
                    : null,
                child: const Text('Quitar nombre'),
              ),
            TextButton(
              key: DeviceNameSection.cancelButtonKey,
              onPressed: editor.saving
                  ? null
                  : () => _add(const DeviceAliasEditCancelled()),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              key: DeviceNameSection.saveButtonKey,
              onPressed: state.canSave
                  ? () => _add(const DeviceAliasSaveRequested())
                  : null,
              child: const Text('Guardar'),
            ),
          ],
        ),
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.message);

  final DeviceAliasMessage message;

  static String _current(String? alias) => alias == null
      ? 'Ahora la tablet figura sin nombre'
      : 'El nombre actual es «$alias»';

  @override
  Widget build(BuildContext context) => switch (message) {
    DeviceAliasSavedMessage(:final removed) => _Status(
      removed ? 'Nombre quitado.' : 'Nombre guardado.',
    ),
    DeviceAliasNotRefreshedMessage() => const _Status(
      'No se pudo consultar el nombre actual. Se muestra el último conocido.',
    ),
    DeviceAliasChangedElsewhereMessage(:final current) => _Status(
      '${_current(current)}: se cambió desde otro lugar. Si guardás, lo '
      'reemplazás.',
    ),
    DeviceAliasRefusedMessage(:final failure) => _Status(
      FailureMessages.forAlias(failure),
      isError: true,
    ),
    DeviceAliasNotSeenMessage(:final current) => _Status(
      'El servidor no respondió al guardar. ${_current(current)}, pero tu '
      'cambio todavía podría llegar más tarde.',
      isError: true,
    ),
    DeviceAliasUnconfirmedMessage() => const _Status(
      'No se pudo confirmar si el cambio de nombre se guardó. Todavía podría '
      'llegar más tarde.',
      isError: true,
    ),
  };
}

/// A line a screen reader announces by itself when it appears.
class _Status extends StatelessWidget {
  const _Status(this.text, {this.isError = false});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        liveRegion: true,
        child: Text(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: isError
                ? theme.colorScheme.error
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.value,
    this.muted = false,
    this.secondary = false,
  });

  final String label;
  final String value;
  final bool muted;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            // Read as a word: some readers spell out capitals.
            semanticsLabel: label,
            style: theme.textTheme.labelSmall?.copyWith(
              letterSpacing: 1.2,
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style:
                (secondary
                        ? theme.textTheme.titleMedium
                        : theme.textTheme.headlineSmall)
                    ?.copyWith(color: muted ? theme.colorScheme.outline : null),
          ),
        ],
      ),
    );
  }
}
