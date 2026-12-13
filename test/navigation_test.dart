import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:selfie_prompt_demo/data/prompt_library.dart';
import 'package:selfie_prompt_demo/pages/library_page.dart';
import 'package:selfie_prompt_demo/pages/prompt_runner_page.dart';

/// 导航链路回归：点列表卡片必须能把提词页推入栈顶。
///
/// 判定口径：
/// - 点击后栈内出现 [PromptRunnerPage] → 导航触发正常；
/// - 点击后仍只有 [LibraryPage] → 属「导航没触发」；
/// - 若推入后首帧抛异常，测试会直接报错（推入但首帧失败）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      // 默认示例跟随语言，测试固定简体中文，标题才是「自我介绍」。
      'prompt_library_settings': '{"language":"zh-Hans"}',
    });
    const channel = MethodChannel('selfie_prompt/capture');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'requestAuth':
          return {'camera': true, 'microphone': true, 'speech': true};
        case 'getRecognitionLocale':
          return {
            'locale': 'zh-CN',
            'onDevice': true,
            'displayName': '中文（设备端）',
          };
        case 'startRecognition':
          return {
            'locale': 'zh-CN',
            'onDevice': true,
            'displayName': '中文（设备端）',
          };
        case 'startRecord':
          return {'started': true, 'path': null, 'duration': 0.0};
        case 'stopRecord':
          return {'path': '/docs/demo.mp4', 'duration': 1.0};
        case 'cancelRecord':
          return {'cancelled': true};
        case 'stopRecognition':
          return {'stopped': true};
        case 'getDocumentsDir':
          return '/docs';
      }
      return null;
    });
  });

  testWidgets('点提示词卡片推入提词页', (tester) async {
    final library = await PromptLibrary.load();

    await tester.pumpWidget(MaterialApp(home: LibraryPage(library: library)));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(LibraryPage), findsOneWidget);
    expect(find.byType(PromptRunnerPage), findsNothing);

    // 点卡片标题（等价于点卡片本体），推入提词页。
    await tester.tap(find.text('自我介绍'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(PromptRunnerPage), findsOneWidget);
  });
}
