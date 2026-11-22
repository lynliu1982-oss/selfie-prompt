import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/capture/native_capture.dart';
import 'package:selfie_prompt_demo/capture/recognition_inspector.dart';
import 'package:selfie_prompt_demo/pages/library_page.dart';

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
              return InspectionCard(inspector: inspector, onReset: inspector.reset);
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
    expect(find.textContaining('音频块 8'), findsOneWidget);
    expect(find.textContaining('结果 2 次'), findsOneWidget);
    expect(find.textContaining('错误码：无'), findsOneWidget);

    controller.add(const CaptureErrorEvent(code: 'recognition_failed', message: '出错'));
    await tester.pump();

    expect(find.textContaining('错误码：recognition_failed'), findsOneWidget);
    expect(find.textContaining('已停止 · 音频块'), findsOneWidget);

    await controller.close();
    inspector.dispose();
  });

  testWidgets('没字时正文写「暂未识别到内容」', (tester) async {
    final controller = StreamController<CaptureEvent>();
    final inspector = RecognitionInspector(eventsOverride: controller.stream)..start();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InspectionCard(inspector: inspector, onReset: inspector.reset),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('暂未识别到内容'), findsOneWidget);
    await controller.close();
    inspector.dispose();
  });
}
