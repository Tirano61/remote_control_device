import 'package:flutter/material.dart';
import 'package:remote_control_device/app/app_dependencies.dart';
import 'package:remote_control_device/app/invalid_build_configuration_app.dart';
import 'package:remote_control_device/app/remote_control_app.dart';
import 'package:remote_control_device/core/config/build_configuration.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(switch (resolveBuildConfiguration(BuildDefines.current)) {
    ValidBuildConfiguration(:final config) => RemoteControlApp(
      dependencies: AppDependencies.bootstrap(config: config),
    ),
    // Nothing is built: no HTTP client, no socket, no credential storage.
    InvalidBuildConfiguration(:final problems) => InvalidBuildConfigurationApp(
      problems: problems,
    ),
  });
}
