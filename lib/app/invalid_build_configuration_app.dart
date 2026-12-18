import 'package:flutter/material.dart';

/// What a build with unusable defines shows instead of the application.
///
/// It replaces all of it: no enrollment form, no request, no socket, and
/// nothing read from or written to the secure storage. The problems name
/// defines and are meant for whoever built the APK; whoever holds the tablet
/// can only report it.
class InvalidBuildConfigurationApp extends StatelessWidget {
  const InvalidBuildConfigurationApp({required this.problems, super.key});

  final List<String> problems;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Asistencia remota',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00629B)),
      ),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Builder(
                  builder: (context) {
                    final theme = Theme.of(context);
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.build_circle_outlined,
                          size: 48,
                          color: theme.colorScheme.error,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Esta versión de la aplicación está mal compilada',
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'No se conectó con ningún servidor. Avise a quien '
                          'administra el sistema: hay que instalar otra '
                          'versión.',
                        ),
                        const SizedBox(height: 16),
                        for (final problem in problems)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(
                              '• $problem',
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
