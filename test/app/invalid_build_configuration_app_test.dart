import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/app/invalid_build_configuration_app.dart';

void main() {
  testWidgets('a wrongly built application says so and offers nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      const InvalidBuildConfigurationApp(
        problems: ['Falta BACKEND_BASE_URL.', 'Otro problema.'],
      ),
    );

    expect(
      find.text('Esta versión de la aplicación está mal compilada'),
      findsOneWidget,
    );
    expect(find.text('• Falta BACKEND_BASE_URL.'), findsOneWidget);
    expect(find.text('• Otro problema.'), findsOneWidget);
    // Nothing that could start an enrollment.
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(ButtonStyleButton), findsNothing);
  });
}
