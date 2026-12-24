import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'services/platform_service.dart';
import 'state/app_state.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    // Full-screen pages, edge-to-edge content and transparent system bars.
    // Individual screens (review/dictation) hide the status bar while active.
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarIconBrightness: Brightness.dark,
    ));
  }
  String? deviceName;
  try {
    deviceName = await PlatformService.deviceName()
        .timeout(const Duration(seconds: 2));
  } catch (_) {
    // The platform name is a convenience; the core keeps its default.
  }
  final state = AppState(preferredDeviceName: deviceName);
  await state.bootstrap();
  runApp(WordSproutApp(state: state));
  if (state.info?.degraded == false) unawaited(state.replication.start());
}
