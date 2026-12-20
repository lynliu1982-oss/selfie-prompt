import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:selfie_prompt_demo/data/prompt_library.dart';
import 'package:selfie_prompt_demo/pages/library_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('selfie_prompt/review');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final card = find.byKey(const ValueKey('review-card'));
  final rate = find.byKey(const ValueKey('review-rate'));
  late bool dismissed;
  late bool opened;
  late bool allowOpen;

  setUp(() {
    dismissed = opened = allowOpen = false;
    SharedPreferences.setMockInitialValues({
      'prompt_library_settings': '{"language":"zh-Hans"}',
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status': return !opened && !dismissed;
        case 'dismiss': dismissed = true; return null;
        case 'openReview': opened = allowOpen; return opened;
        default: throw MissingPluginException();
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel,null));

  Future<void> home(WidgetTester tester) async {
    final library = await PromptLibrary.load();
    await tester.pumpWidget(MaterialApp(home: LibraryPage(library:library)));
    await tester.pumpAndSettle();
  }

  testWidgets('invitation precedes prompts and close only lasts for the process', (tester) async {
    await home(tester);
    expect(tester.getBottomLeft(card).dy, lessThan(tester.getTopLeft(find.text('自我介绍')).dy));
    await tester.tap(find.byKey(const ValueKey('review-close')));
    await tester.pumpAndSettle();
    expect(dismissed,isTrue);
    expect(opened,isFalse);
    expect(card,findsNothing);
    await tester.pumpWidget(const SizedBox());
    await home(tester);
    expect(card,findsNothing);
    await tester.pumpWidget(const SizedBox());
    dismissed = false;
    await home(tester);
    expect(card,findsOneWidget);
  });

  testWidgets('failed link allows retry and successful opening hides the invitation', (tester) async {
    await home(tester);
    await tester.tap(rate);
    await tester.pumpAndSettle();
    expect(rate,findsOneWidget);
    allowOpen = true;
    await tester.tap(rate);
    await tester.pumpAndSettle();
    expect(opened,isTrue);
    expect(card,findsNothing);
    await tester.pumpWidget(const SizedBox());
    await home(tester);
    expect(card,findsNothing);
  });
}
