import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import 'app/app_theme.dart';
import 'data/prompt_library.dart';
import 'diag/diag_log.dart';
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
}

class SelfiePromptApp extends StatelessWidget {
  final PromptLibrary library;

  const SelfiePromptApp({super.key, required this.library});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '自拍提词',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: LibraryPage(library: library),
    );
  }
}
