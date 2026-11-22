import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/capture/inspection_card.dart';
import 'package:selfie_prompt_demo/capture/native_capture.dart';
import 'package:selfie_prompt_demo/capture/recognition_inspector.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('卡片显示 partial 文本、音频块/结果次数与错误码状态行', (tester) async {
    final controller = StreamController<CaptureEvent>();
    final inspector = RecognitionInspector(eventsOverride: controller.stream)..start();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setSB) {
              inspector.onChanged = () => setSB(() {});
              return SizedBox(height: 300, child: InspectionCard(inspector: inspector));
            },
          ),
        ),
      ),
    );

    controller.add(const RecognitionEvent(
      text: '你好',
      isFinal: false,
      taps: 5,
      buffers: 3,
    ));
    controller.add(const RecognitionEvent(
      text: '世界',
      isFinal: false,
      taps: 8,
      buffers: 6,
    ));
    await tester.pump();

    expect(find.text('你好'), findsOneWidget);
    expect(find.text('世界'), findsOneWidget);
    expect(find.text('识别中 · 音频块 8 · 结果 2 次 · 错误码：无'), findsOneWidget);

    controller.add(const CaptureErrorEvent(code: 'recognition_failed', message: '出错'));
    await tester.pump();

    expect(find.text('已停止 · 音频块 8 · 结果 2 次 · 错误码：recognition_failed'), findsOneWidget);

    await controller.close();
    inspector.dispose();
  });

  testWidgets('没字时正文写「暂未识别到内容」', (tester) async {
    final controller = StreamController<CaptureEvent>();
    final inspector = RecognitionInspector(eventsOverride: controller.stream)..start();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(height: 300, child: InspectionCard(inspector: inspector)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('暂未识别到内容'), findsOneWidget);
    await controller.close();
    inspector.dispose();
  });

  test('三分支结论：块=0 提示麦克风；有块无结果提示听写模型；有结果归超时重试', () {
    final noAudio = RecognitionInspector();
    noAudio.status = InspectionStatus.stopped;
    noAudio.lastErrorCode = 'permission_microphone_denied';
    expect(noAudio.outcomeTitle, contains('没有接收到麦克风音频'));
    expect(noAudio.outcomeDetail, contains('音频块 0'));

    final noResult = RecognitionInspector();
    noResult.status = InspectionStatus.stopped;
    noResult.taps = 8;
    noResult.buffers = 6;
    expect(noResult.outcomeTitle, contains('已收到音频但没有识别出内容'));
    expect(noResult.outcomeTitle, contains('设置 → 通用 → 键盘 → 听写'));
    expect(noResult.outcomeDetail, contains('结果 0 次'));

    final hasResult = RecognitionInspector();
    hasResult.status = InspectionStatus.stopped;
    hasResult.taps = 12;
    hasResult.partialCount = 2;
    expect(hasResult.outcomeTitle, equals('识别超时，请重试'));
    expect(hasResult.outcomeDetail, contains('结果 2 次'));
  });

  test('未发生任何识别事件时不下结论', () {
    final idle = RecognitionInspector();
    expect(idle.outcomeTitle, isNull);
  });
}
