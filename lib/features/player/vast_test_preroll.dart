import 'package:flutter/services.dart';

/// Explicitly enabled only on the unsigned experimental APK workflow.
const vastTestBuild = bool.fromEnvironment('ANIMEPLEX_VAST_TEST');

bool shouldShowVastTestPreroll({
  required bool enabled,
  required bool android,
  required bool tv,
  required bool downloaded,
  required bool recovery,
  required bool preview,
  required bool party,
  required bool external,
}) =>
    enabled && android && !tv && !downloaded && !recovery &&
    !preview && !party && !external;

/// Native IMA handles the ad's own tracking and skip UI. A missing SDK,
/// unavailable ad, or network failure must not block content playback.
Future<bool> showVastTestPreroll({
  MethodChannel channel = const MethodChannel('animeplex/vast_test'),
}) async {
  try {
    return await channel.invokeMethod<bool>('show') ?? true;
  } on PlatformException {
    return true;
  } on MissingPluginException {
    return true;
  }
}
