import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:optilect/core/services/tts_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flutter_tts');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => 1);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('TtsService.setSpeed steps in 0.25x and clamps to [0.5, 2.0]', () async {
    final tts = TtsService();

    expect(await tts.setSpeed(1.13), 1.25);
    expect(await tts.setSpeed(0.1), 0.5);
    expect(await tts.setSpeed(3.5), 2.0);
    expect(await tts.setSpeed(1.75), 1.75);

    tts.dispose();
  });
}
