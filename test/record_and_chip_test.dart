import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:selfie_prompt_demo/data/prompt_library.dart';
import 'package:selfie_prompt_demo/pages/prompt_runner_page.dart';

/// 录像链路容错 + 语种 chip 三态 / 窄屏不溢出回归。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MethodChannel channel;
  Object? localeError;
  Object? recordError;
  String? longDisplayName;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    localeError = null;
    recordError = null;
    longDisplayName = null;
    channel = const MethodChannel('selfie_prompt/capture');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'requestAuth':
          return {'camera': true, 'microphone': true, 'speech': true};
        case 'getRecognitionLocale':
          if (localeError != null) throw localeError!;
          return {
            'locale': 'zh-CN',
            'onDevice': true,
            'displayName': longDisplayName ?? '中文（设备端）',
          };
        case 'startRecognition':
          if (localeError != null) throw localeError!;
          return {
            'locale': 'zh-CN',
            'onDevice': true,
            'displayName': longDisplayName ?? '中文（设备端）',
          };
        case 'startRecord':
          if (recordError != null) throw recordError!;
          return {'started': true, 'path': null, 'duration': 0.0};
        case 'stopRecord':
          return {
            'path': '/docs/demo.mp4',
            'duration': 1.0,
            'fileSizeBytes': 1024 * 1024,
            'album': {'saved': true, 'assetId': 'asset-1'},
          };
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

  Future<PromptLibrary> pumpRunner(WidgetTester tester) async {
    final library = await PromptLibrary.load();
    await tester.pumpWidget(
      MaterialApp(home: PromptRunnerPage(library: library, item: library.items.first)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    return library;
  }

  testWidgets('提词页显示三个独立控制，隐藏识别语种和句数', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final library = await PromptLibrary.load();
    await tester.pumpWidget(
      MaterialApp(home: PromptRunnerPage(library: library, item: library.items.first)),
    );
    expect(find.text('Aa'), findsOneWidget);
    expect(find.byIcon(Icons.tune), findsOneWidget);
    expect(find.byIcon(Icons.cameraswitch_outlined), findsOneWidget);
    expect(library.settings.autoScroll, isTrue);
    await tester.tap(find.byIcon(Icons.graphic_eq));
    await tester.pump();
    expect(library.settings.autoScroll, isFalse);
    expect(find.byIcon(Icons.pan_tool_outlined), findsOneWidget);
    expect((await PromptLibrary.load()).settings.autoScroll, isFalse);
    await tester.tap(find.byIcon(Icons.pan_tool_outlined));
    await tester.pump();
    expect(library.settings.autoScroll, isTrue);
    expect(find.textContaining(RegExp(r'^\d+/\d+$')), findsNothing);

    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.textContaining('识别：'), findsNothing);
  });

  testWidgets('语种解析失败时右侧控制仍可见', (tester) async {
    localeError = PlatformException(
      code: 'locale_unsupported',
      message: '不支持该语种',
      details: {'candidates': ['zh-CN']},
    );
    await pumpRunner(tester);
    await tester.pump();
    expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
    expect(find.textContaining('识别：'), findsNothing);
  });

  testWidgets('320pt 窄屏超长语种文案不出现 RenderFlex 溢出', (tester) async {
    longDisplayName =
        'English（在线）abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz';
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    await pumpRunner(tester);
    expect(tester.takeException(), isNull);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('startRecord 抛 PlatformException 时不弹提示框（用户定：一个都不弹）', (tester) async {
    recordError = PlatformException(
      code: 'writer_setup_failed',
      message: '视频写入器创建失败：模拟错误',
    );
    await pumpRunner(tester);

    await tester.tap(find.byIcon(Icons.videocam));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(SnackBar), findsNothing);
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('Capture positions and individual sliders at $width', (tester) async {
      tester.view.physicalSize = Size(width, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final library = await pumpRunner(tester);
      await tester.pump();
      Rect bounds(String id) => tester.getRect(find.byKey(ValueKey(id)));
      expect(bounds('record-timer').center.dx, closeTo(width / 2, .1));
      expect(bounds('flip-camera').right, closeTo(width - 12, .1));
      for (var i = 0; i < 6; i++) {
        final bar = bounds('meter-bar-$i');
        expect(bar.height, greaterThan(bar.width));
        expect(bar.right, lessThan(bounds('record-timer').left));
      }
      expect(find.byKey(const ValueKey('meter-bar-6')), findsNothing);
      final track = tester.getRect(find.byType(LinearProgressIndicator));
      expect(track.height, 2);
      expect(bounds('control-content').bottom - track.bottom, closeTo(5, .1));
      expect(track.top, greaterThan(tester.getBottomLeft(find.byIcon(Icons.videocam)).dy));
      expect(bounds('control-content').bottom, closeTo(743, .1));
      final top = bounds('control-content').top;
      await tester.tap(find.text('Aa'));
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).max, 34);
      await tester.tap(find.byIcon(Icons.tune));
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).max, 90);
      await tester.drag(find.byType(Slider), const Offset(120, 0));
      await tester.pump();
      expect(library.settings.sheetOpacity, greaterThan(.3));
      expect(bounds('control-content').top, closeTo(top, .1));
      await tester.tap(find.byIcon(Icons.tune));
      await tester.pump();
      expect(find.byType(Slider), findsNothing);
      final start = bounds('capture-board');
      await tester.dragFrom(start.topCenter + const Offset(0, 39), const Offset(0, 90));
      await tester.pump();
      final moved = bounds('capture-board');
      expect(moved.top, greaterThan(start.top));
      expect(moved.size, start.size);
      expect(library.settings.panelTop, closeTo(moved.top / 750, .001));
      await tester.drag(find.byIcon(Icons.open_with), const Offset(0, 650));
      await tester.pump(const Duration(milliseconds: 350));
      final board = bounds('capture-board');
      expect(top - board.bottom, closeTo(5, .1)); // Includes one point of panel border.
      expect(board.overlaps(bounds('meter-bar-0')), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
