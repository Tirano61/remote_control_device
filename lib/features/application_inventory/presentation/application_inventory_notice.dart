import 'package:flutter/material.dart';

/// Tells the user which applications are looked at, and what for.
///
/// Shown when the device is activated and, for the ones activated before this
/// existed, on the main screen.
class ApplicationInventoryNotice extends StatelessWidget {
  const ApplicationInventoryNotice({super.key});

  static const String text =
      'Para facilitar el soporte, esta app comprueba qué aplicaciones de '
      'Balanzas Hook están instaladas y su versión, y se lo informa al '
      'servicio técnico. No consulta otras aplicaciones.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.info_outline,
          size: 18,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// A page's [child] with the [ApplicationInventoryNotice] under it.
///
/// Last, and outside the content, on purpose: it neither pushes PERMITIR or
/// FINALIZAR further down nor moves the logo that is centred beside them.
class ApplicationInventoryNoticeBelow extends StatelessWidget {
  const ApplicationInventoryNoticeBelow({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      child,
      const SizedBox(height: 24),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: const ApplicationInventoryNotice(),
      ),
    ],
  );
}
