import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:selfie_prompt_demo/data/prompt_library.dart';
import 'package:selfie_prompt_demo/pages/editor_page.dart';
import 'package:selfie_prompt_demo/pages/library_page.dart';
import 'package:selfie_prompt_demo/pages/prompt_runner_page.dart';

/// 进页回归：首帧不抛、导航能推入、反复进 5 次不挂、窄屏长文案不溢出。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MethodChannel channel;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      // 默认示例跟随语言，测试固定简体中文，标题才是「自我介绍」。
      'prompt_library_settings': '{"language":"zh-Hans"}',
    });
    channel = const MethodChannel('selfie_prompt/capture');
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
        case 'stopRecognition':
          return {'stopped': true};
        case 'getDocumentsDir':
          return '/docs';
      }
      return null;
    });
  });

  testWidgets('editor opens the shared recorder with a hidden empty board', (tester) async {
    tester.view.physicalSize = const Size(375,812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final library = await PromptLibrary.load();
    await library.updateSettings(library.settings.copyWith(language: 'en'));
    await tester.pumpWidget(MaterialApp(home: LibraryPage(library: library)));
    await tester.tap(find.descendant(of: find.byType(TabBar),matching: find.text('Edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.videocam_outlined).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    final page = tester.widget<PromptRunnerPage>(find.byType(PromptRunnerPage));
    expect(page.fromEditor, isTrue);
    expect(page.item.text, isEmpty);
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toggle-prompt-board')));
    await tester.pump();
    expect(find.byKey(const ValueKey('capture-board')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('landscape rail, board and rotation', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844,390);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final library = await PromptLibrary.load();
    await tester.pumpWidget(MaterialApp(home: PromptRunnerPage(
        library: library, item: library.items.first)));
    await tester.pump(const Duration(milliseconds: 300));
    Finder keyed(String key) => find.byKey(ValueKey(key));
    final board = keyed('capture-board');
    final rail = keyed('control-content');
    for (final size in [const Size(844,390),const Size(568,320)]) {
      tester.view.physicalSize = size;
      await tester.pump();
      final area = tester.getRect(rail);
      final rect = tester.getRect(board);
      expect(area.left, greaterThan(size.width * .7));
      expect(rect.right, lessThan(area.left));
      expect(rect.height, greaterThan(rect.width));
      expect(area.bottom, lessThanOrEqualTo(size.height));
      for (final id in ['flip-camera','autoScroll','toggle-prompt-board',
          'fontSize','sheetOpacity','retake','pause','video','audioRecord']) {
        expect(area.contains(tester.getCenter(keyed(id))),isTrue,reason:id);
      }
      expect(tester.takeException(),isNull);
    }
    await tester.tap(keyed('sheetOpacity'));
    await tester.pump();
    expect(find.byType(Slider), findsOneWidget);
    await tester.tap(keyed('sheetOpacity'));
    await tester.pump();
    await tester.drag(find.byIcon(Icons.open_with),const Offset(-65,0));
    await tester.pump(const Duration(milliseconds: 350));
    expect(library.settings.landscapeBoard,isNotNull);
    expect(library.settings.hasPanelRect,isFalse);
    final moved = tester.getRect(board);
    tester.view.physicalSize = const Size(320,568);
    await tester.pump();
    await tester.pump();
    expect(tester.getSize(rail).width,greaterThan(260));
    tester.view.physicalSize = const Size(568,320);
    await tester.pump();
    expect(tester.getRect(board).left,closeTo(moved.left,0.1));
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('capture board toggle and adjustment labels', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final library = await PromptLibrary.load();
    await library.updateSettings(library.settings.copyWith(language: 'en'));
    await tester.pumpWidget(MaterialApp(
      home: PromptRunnerPage(library: library, item: library.items.first),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    final toggle = find.byKey(const ValueKey('toggle-prompt-board'));
    final board = find.byKey(const ValueKey('capture-board'));
    final text = find.descendant(of: board, matching: find.byType(Scrollable));
    expect(text, findsWidgets);
    await tester.tap(toggle);
    await tester.pump();
    expect(text, findsNothing);
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    expect(text, findsWidgets);
    await tester.tap(find.text('Aa'));
    await tester.pump();
    final size = tester.widget<Text>(find.text('Font size')).style!.fontSize;
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pump();
    final opacity = tester.widget<Text>(find.text('Prompt board opacity'));
    expect(opacity.style!.fontSize, size);
    expect(opacity.softWrap, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('直接 pump 提词页首帧不抛异常', (tester) async {
    final library = await PromptLibrary.load();
    await tester.pumpWidget(
      MaterialApp(home: PromptRunnerPage(library: library, item: library.items.first)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.byType(PromptRunnerPage), findsOneWidget);
  });

  testWidgets('点新建按钮推入编辑页', (tester) async {
    final library = await PromptLibrary.load();
    await tester.pumpWidget(MaterialApp(home: LibraryPage(library: library)));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('新建提示词'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.byType(EditorPage), findsOneWidget);
  });

  testWidgets('列表点卡片后提词页入栈成功', (tester) async {
    final library = await PromptLibrary.load();
    await tester.pumpWidget(MaterialApp(home: LibraryPage(library: library)));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('自我介绍'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.byType(PromptRunnerPage), findsOneWidget);
  });

  testWidgets('连续进页 5 次再返回，无异常', (tester) async {
    final library = await PromptLibrary.load();
    await tester.pumpWidget(MaterialApp(home: LibraryPage(library: library)));
    await tester.pump(const Duration(milliseconds: 100));

    for (var i = 0; i < 5; i++) {
      await tester.tap(find.text('自我介绍'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull, reason: '第 ${i + 1} 次进页抛异常');
      expect(find.byType(PromptRunnerPage), findsOneWidget);

      Navigator.of(tester.element(find.byType(PromptRunnerPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull, reason: '第 ${i + 1} 次返回抛异常');
      expect(find.byType(PromptRunnerPage), findsNothing);
    }
  });

  testWidgets('320pt 窄屏 + 超长语种文案不 RenderFlex 溢出', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getRecognitionLocale' || call.method == 'startRecognition') {
        return {
          'locale': 'en-US',
          'onDevice': false,
          'displayName':
              'English（在线）abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz',
        };
      }
      if (call.method == 'requestAuth') {
        return {'camera': true, 'microphone': true, 'speech': true};
      }
      return null;
    });

    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    final library = await PromptLibrary.load();
    await tester.pumpWidget(
      MaterialApp(home: PromptRunnerPage(library: library, item: library.items.first)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
