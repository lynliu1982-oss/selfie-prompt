import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:selfie_prompt_demo/capture/native_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('页面和识别服务同时收到同一个原生音量事件', () async {
    const channel = MethodChannel('selfie_prompt/capture_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var listenCount = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listen') listenCount++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final page = NativeCaptureService().events().first;
    final speech = NativeCaptureService().events().first;
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'type': 'audio_level',
        'level': 0.75,
      }),
      null,
    );
    for (final event in await Future.wait([page, speech])) {
      expect(event, isA<AudioLevelEvent>().having((e) => e.level, 'level', 0.75));
    }
    expect(listenCount, 1);
  });

  test('通道永不返回时归一为 channel_timeout，details 带 method 名', () async {
    const channel = MethodChannel('selfie_prompt/capture');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) => Completer<dynamic>().future);

    final service = NativeCaptureService();
    await expectLater(
      service.getRecognitionLocale(),
      throwsA(
        isA<NativeCaptureException>()
            .having((e) => e.code, 'code', 'channel_timeout')
            .having((e) => (e.details as Map?)?['method'], 'method', 'getRecognitionLocale'),
      ),
    );
  });
}
