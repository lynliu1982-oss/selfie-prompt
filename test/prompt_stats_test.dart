import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/data/prompt_stats.dart';
import 'package:selfie_prompt_demo/i18n/app_strings.dart';

void main() {
  test('reading time and sentence labels', () {
    final chinese = PromptStats.measure('你好！\n世界。', 'zh');
    expect(chinese.label('zh'), '2 句 · 4 字 · 预计朗读 00:01');
    expect(PromptStats.measure("It's time!", 'en').label('en'),
        '1 sentence · 2 words · ≈ 00:01');
    expect(PromptStats.measure(' --- ', 'en').duration, '00:00');
    expect(PromptStats.measure('字' * 250, 'zh').duration, '01:00');
    expect(PromptStats.measure('word ' * 140, 'en').duration, '01:00');
    expect(PromptStats.measure('word ' * 8400, 'en').duration, '01:00:00');
  });

  test('mixed scripts and localized placeholders', () {
    final mixed = PromptStats.measure('你好，Flutter world!', 'zh');
    expect(mixed.characters, 2);
    expect(mixed.words, 2);
    expect(mixed.seconds, 2);
    for (final code in AppStrings.languageOptions.keys.where((k) => k != 'system')) {
      final lang = AppStrings.resolve(code);
      final label = mixed.label(lang);
      expect(label, isNot(contains('{')));
      expect(label, contains('00:02'));
    }
  });
}
