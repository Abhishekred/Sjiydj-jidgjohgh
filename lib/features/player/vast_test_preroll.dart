import 'package:flutter/services.dart';

const _guideChannel = MethodChannel('animeplex/vast_test');

/// Opens only AnimePlex's owned video. The native player selects the fixed
/// content and its matching ad tag; arbitrary stream URLs are not accepted.
Future<bool> openOriginalGuide({MethodChannel channel = _guideChannel}) async {
  try {
    return await channel.invokeMethod<bool>('openGuide') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<bool> originalVideoPrivacyOptionsRequired({MethodChannel channel = _guideChannel}) async {
  try {
    return await channel.invokeMethod<bool>('privacyRequired') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<void> openOriginalVideoPrivacyOptions({MethodChannel channel = _guideChannel}) async {
  try {
    await channel.invokeMethod<void>('privacyOptions');
  } on PlatformException {
    // Playback does not require consent; live ad requests do.
  } on MissingPluginException {
    // Only Android implements this channel.
  }
}
