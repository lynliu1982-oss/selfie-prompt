import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:selfie_prompt_demo/capture/native_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
