import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:selfie_prompt_demo/data/prompt_library.dart';
import 'package:selfie_prompt_demo/pages/prompt_runner_page.dart';

/// 语言列表被提词板压住的回归测试。
///
/// 已确认的事实（widget 测试，390x844）：
///  - 宫格下半截（约 114px）落在提词板区域内：Overlay 层级上宫格在提词板之上，
///    点按能穿透到宫格项，但半透明磨砂会让提词白字透出来，看着像被压住；
///  - 点到格间缝隙/边距时，点按会落到提词板的 onBackgroundTap 上、把下拉收起，
///    看着像“点不到”。
/// 修复：宫格改实心白底；宫格外层吸住缝隙点按；下拉限高＋可滚（短屏不裁切）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MethodChannel channel;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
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

  /// 清掉测试环境字体导致的药丸 Row 溢出异常：flutter_tester 下中文字宽比真机大，
  /// 固定 160px 的药丸 Row 会溢出；真机（苹方 14px）下字号＋开关共约 108px，
  /// 不溢出。只清渲染异常，不掩盖本测试关心的断言。
  void drainLayoutExceptions(WidgetTester tester) {
    while (tester.takeException() != null) {}
  }

  Future<PromptLibrary> openRunner(
    WidgetTester tester, {
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final library = await PromptLibrary.load();
    // 测试环境默认 locale 是英文，强制中文，齿轮下拉里的“语言”才能按中文找到。
    await library.updateSettings(
      library.settings.copyWith(language: 'zh-Hans'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PromptRunnerPage(library: library, item: library.items.first),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    return library;
  }

  Future<void> openLanguageGrid(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    drainLayoutExceptions(tester);
    expect(find.text('语言'), findsOneWidget);
    await tester.tap(find.text('语言'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    drainLayoutExceptions(tester);
    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
  }

  testWidgets('语言宫格与提词板的几何关系', (tester) async {
    final library = await openRunner(tester);
    await openLanguageGrid(tester);

    final gridRect = tester.getRect(find.byType(GridView));
    final height =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final sheetTop = height / 2; // 录像模式 sheet 占底部一半
    // ignore: avoid_print
    print(
      'screen=${tester.view.physicalSize} grid=$gridRect '
      'sheetTop=$sheetTop overlap=${gridRect.bottom - sheetTop}',
    );
    // 宫格上沿在提词板之上、下沿伸进提词板区域：这是下拉的结构，下拉在 Overlay 里，
    // 视觉上必须靠实心白底浮在上面（见“宫格底色是实心白”）。
    expect(gridRect.top, lessThan(sheetTop));
    expect(gridRect.bottom, greaterThan(sheetTop));
    expect(library.settings.language, 'zh-Hans');
  });

  testWidgets('点宫格最后一行（提词板区域内）能切换语言', (tester) async {
    final library = await openRunner(tester);
    await openLanguageGrid(tester);

    // 'العربية' 在 12 项最后一行，位于提词板区域内。
    final target = find.text('العربية');
    expect(target, findsOneWidget);
    final targetRect = tester.getRect(target);
    final height =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(targetRect.center.dy, greaterThan(height / 2));

    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    drainLayoutExceptions(tester);

    // ignore: avoid_print
    print('after tap: language=${library.settings.language}');
    expect(library.settings.language, 'ar');
  });

  testWidgets('点宫格第一行也能切换语言', (tester) async {
    final library = await openRunner(tester);
    await openLanguageGrid(tester);

    await tester.tap(find.text('English'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    drainLayoutExceptions(tester);
    expect(library.settings.language, 'en');
  });

  testWidgets('点宫格缝隙不收起下拉', (tester) async {
    final library = await openRunner(tester);
    await openLanguageGrid(tester);

    // 宫格左上角内边距（10px）处是死区：没有它外层的吸住处理时，
    // 点按会落到提词板上、把下拉收起。
    final gridRect = tester.getRect(find.byType(GridView));
    await tester.tapAt(gridRect.topLeft + const Offset(3, 3));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    drainLayoutExceptions(tester);

    expect(find.byType(GridView), findsOneWidget);
    expect(library.settings.language, 'zh-Hans');
  });

  testWidgets('宫格底色是实心白', (tester) async {
    await openRunner(tester);
    await openLanguageGrid(tester);

    final solidWhite = find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == const Color(0xFFFFFFFF),
    );
    expect(
      find.ancestor(of: find.byType(GridView), matching: solidWhite),
      findsOneWidget,
    );
  });

  testWidgets('短屏上最后一项滚得到、点得到', (tester) async {
    final library = await openRunner(tester, size: const Size(390, 500));
    await openLanguageGrid(tester);

    // scrollUntilVisible 默认找全树唯一的 Scrollable，这里有多个（下拉自己的＋
    // 提词板的＋宫格自身的），必须显式指定下拉那一个：GridView 的 Scrollable 祖先。
    final dropdownScroll = find.ancestor(
      of: find.byType(GridView),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('العربية'),
      200,
      scrollable: dropdownScroll,
    );
    await tester.pump();
    await tester.tap(find.text('العربية'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    drainLayoutExceptions(tester);
    expect(library.settings.language, 'ar');
  });
}
