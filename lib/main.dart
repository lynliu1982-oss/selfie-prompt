import 'package:flutter_localizations/flutter_localizations.dart';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'app/app_theme.dart';
import 'data/prompt_library.dart';
import 'data/usage_counter.dart';
import 'diag/diag_log.dart';
import 'i18n/app_strings.dart';
import 'pages/library_page.dart';

String _topLines(StackTrace? stack, [int n = 5]) {
  if (stack == null) return '';
  return stack.toString().split('\n').take(n).join(' | ');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 全局未捕获异常落 diag，Release 下不再整页静默白屏；原始错误仍走默认上报。
  FlutterError.onError = (details) {
    DiagLog.instance.log('uncaught', {
      'phase': details.summary,
      'error': details.exceptionAsString(),
      'stack': _topLines(details.stack),
    });
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    DiagLog.instance.log('uncaught', {
      'error': error.runtimeType.toString(),
      'message': error.toString(),
      'stack': _topLines(stack),
    });
    return true;
  };

  final library = await PromptLibrary.load();
  runApp(SelfiePromptApp(library: library));
  UsageCounter.start();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await const MethodChannel('selfie_prompt/intro').invokeMethod<void>('first', AppStrings.resolve(library.settings.language));
    });
  }
}

class SelfiePromptApp extends StatelessWidget {
  final PromptLibrary library;

  const SelfiePromptApp({super.key, required this.library});

  @override
  Widget build(BuildContext context) {
    // 语言改动时重建 MaterialApp，App 标题（任务切换器里显示的）也跟语言走。
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final lang = AppStrings.resolve(library.settings.language);
        return MaterialApp(
          locale: lang == 'zh-Hant' ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant') : Locale(lang),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [
            Locale('en'), Locale('zh'), Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
            Locale('ja'), Locale('ko'), Locale('es'), Locale('fr'), Locale('de'),
            Locale('pt'), Locale('ru'), Locale('ar'),
          ],
          title: AppStrings.text(lang, 'appTitle'),
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(),
          home: LibraryPage(library: library),
        );
      },
    );
  }
}
