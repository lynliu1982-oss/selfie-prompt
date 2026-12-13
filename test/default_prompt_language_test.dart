import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:selfie_prompt_demo/data/prompt_library.dart';
import 'package:selfie_prompt_demo/i18n/app_strings.dart';
import 'package:selfie_prompt_demo/prompt/prompt_text_model.dart';

/// 默认提示词语言跟随系统/App 语言：
///  - 首次安装按当前语言注入；
///  - 没改过的示例随语言切换自动换，用户改过的不覆盖；
///  - 删掉的示例不因换语言自己回来。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void seed({AppSettings? settings, List<PromptItem>? items}) {
    SharedPreferences.setMockInitialValues({
      if (settings != null)
        'prompt_library_settings': jsonEncode(settings.toJson()),
      if (items != null)
        'prompt_library_items':
            jsonEncode(items.map((e) => e.toJson()).toList()),
    });
  }

  test('11 种语言都有默认提示词，中文正好 150 字', () {
    const langs = [
      'zh',
      'zh-Hant',
      'en',
      'ja',
      'ko',
      'es',
      'fr',
      'de',
      'pt',
      'ru',
      'ar',
    ];
    for (final lang in langs) {
      final sample = AppStrings.samplePrompt(lang);
      expect(sample.title, isNotEmpty, reason: lang);
      expect(sample.body.length, greaterThan(50), reason: lang);
    }
    final zh = AppStrings.samplePrompt('zh').body;
    expect(zh.replaceAll(RegExp(r'[\s，。！？、；：]'), '').length, 150);
  });

  test('首次安装按当前语言注入示例，英文能按句分段', () async {
    seed(settings: const AppSettings(language: 'en'));
    final library = await PromptLibrary.load();

    expect(library.items, hasLength(1));
    expect(library.items.first.title, 'Self-introduction');
    expect(library.items.first.sentenceCount, greaterThan(1));
    expect(
      PromptTextModel(library.items.first.text).segments.length,
      library.items.first.sentenceCount,
    );
  });

  test('旧版中文示例在英文环境启动时换成英文', () async {
    seed(
      settings: const AppSettings(language: 'en'),
      items: [
        PromptItem(
          id: 'sample-self-intro',
          title: '自我介绍',
          text: '大家好，欢迎来到我的自拍介绍。\n'
              '今天想和你聊聊我最近在做的项目。\n'
              '我平时喜欢拍照、剪辑视频，也乐于尝试新的工具。\n'
              '如果你喜欢这类内容，记得点个关注。\n'
              '我们下期再见，拜拜。',
        ),
      ],
    );
    final library = await PromptLibrary.load();

    expect(library.items.first.title, 'Self-introduction');
  });

  test('没改过的示例随语言切换自动换', () async {
    seed(settings: const AppSettings(language: 'zh-Hans'));
    final library = await PromptLibrary.load();
    expect(library.items.first.title, '自我介绍');

    await library.updateSettings(
      library.settings.copyWith(language: 'en'),
    );
    expect(library.items.first.title, 'Self-introduction');

    await library.updateSettings(
      library.settings.copyWith(language: 'ja'),
    );
    expect(library.items.first.title, '自己紹介');
  });

  test('用户改过的示例不被语言切换覆盖', () async {
    seed(
      settings: const AppSettings(language: 'en'),
      items: [
        PromptItem(
          id: 'sample-self-intro',
          title: '自我介绍',
          text: '这是我自己改的稿子。',
        ),
      ],
    );
    final library = await PromptLibrary.load();
    expect(library.items.first.text, '这是我自己改的稿子。');

    await library.updateSettings(
      library.settings.copyWith(language: 'ja'),
    );
    expect(library.items.first.text, '这是我自己改的稿子。');
  });

  test('删掉的示例不因换语言自己回来', () async {
    seed(
      settings: const AppSettings(
        language: 'en',
        showDefaultPrompt: false,
      ),
      items: const [],
    );
    final library = await PromptLibrary.load();

    await library.updateSettings(
      library.settings.copyWith(language: 'ja'),
    );
    expect(library.items, isEmpty);
  });
}
