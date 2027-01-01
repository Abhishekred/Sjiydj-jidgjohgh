import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/player/vast_test_preroll.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  bool eligible({bool enabled = true, bool android = true, bool tv = false,
    bool downloaded = false, bool recovery = false, bool preview = false,
    bool party = false, bool external = false}) =>
      shouldShowVastTestPreroll(enabled: enabled, android: android, tv: tv,
        downloaded: downloaded, recovery: recovery, preview: preview,
        party: party, external: external);

  test('only experimental Android phone playback gets a pre-roll', () {
    expect(eligible(), isTrue);
    expect(eligible(enabled: false), isFalse);
    expect(eligible(android: false), isFalse);
    expect(eligible(tv: true), isFalse);
    expect(eligible(downloaded: true), isFalse);
    expect(eligible(recovery: true), isFalse);
    expect(eligible(preview: true), isFalse);
    expect(eligible(party: true), isFalse);
    expect(eligible(external: true), isFalse);
  });

  test('test ad completion, skip/back and missing ad are fail-open', () async {
    const channel = MethodChannel('animeplex/vast_test');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'show');
      expect(call.arguments, isNull);
      return true;
    });
    expect(await showVastTestPreroll(channel: channel), isTrue);
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    expect(await showVastTestPreroll(channel: channel), isFalse);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'no_ad');
    });
    expect(await showVastTestPreroll(channel: channel), isTrue);
    messenger.setMockMethodCallHandler(channel, null);
    expect(await showVastTestPreroll(channel: channel), isTrue);
  });
}
