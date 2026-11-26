import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('startup displays the library after loading preferences', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const SelfiePromptApp());
    await tester.pumpAndSettle();

    expect(find.text('自我介绍'), findsOneWidget);
  });

  testWidgets('startup shows a readable error and can retry loading', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'prompt_library_items': 'invalid JSON',
    });

    await tester.pumpWidget(const SelfiePromptApp());
    await tester.pumpAndSettle();

    expect(find.text('暂时无法读取本地提示词'), findsOneWidget);
    SharedPreferences.setMockInitialValues({});
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(find.text('自我介绍'), findsOneWidget);
  });
}
