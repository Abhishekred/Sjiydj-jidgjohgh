import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/player/vast_test_preroll.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('animeplex/vast_test');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('guide launches without user-supplied media or ad URLs', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'openGuide');
      expect(call.arguments, isNull);
      return true;
    });
    expect(await openOriginalGuide(channel: channel), isTrue);
  });

  test('guide gracefully handles unsupported native player', () async {
    expect(await openOriginalGuide(channel: channel), isFalse);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'unavailable');
    });
    expect(await openOriginalGuide(channel: channel), isFalse);
  });

  test('privacy options have their own native methods', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      expect(call.arguments, isNull);
      return call.method == 'privacyRequired' ? true : null;
    });
    expect(await originalVideoPrivacyOptionsRequired(channel: channel), isTrue);
    await openOriginalVideoPrivacyOptions(channel: channel);
    expect(calls, ['privacyRequired', 'privacyOptions']);
  });
}
