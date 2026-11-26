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

void main() {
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

  runApp(const SelfiePromptApp());
}

class SelfiePromptApp extends StatelessWidget {
  final PromptLibrary? library;

  const SelfiePromptApp({super.key, this.library});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '自拍提词',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: switch (library) {
        final library? => LibraryPage(library: library),
        null => const _LibraryStartup(),
      },
    );
  }
}

class _LibraryStartup extends StatefulWidget {
  const _LibraryStartup();

  @override
  State<_LibraryStartup> createState() => _LibraryStartupState();
}

class _LibraryStartupState extends State<_LibraryStartup> {
  late Future<PromptLibrary> _library = _load();

  Future<PromptLibrary> _load() async {
    try {
      return await PromptLibrary.load().timeout(const Duration(seconds: 8));
    } catch (error, stack) {
      DiagLog.instance.log('library_load_failed', {
        'error': error.runtimeType.toString(),
        'stack': _topLines(stack),
      });
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PromptLibrary>(
      future: _library,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(
              child: CircularProgressIndicator(semanticsLabel: '正在加载提示词'),
            ),
          );
        }
        final library = snapshot.data;
        if (library != null) return LibraryPage(library: library);

        return Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('暂时无法读取本地提示词'),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    final library = _load();
                    setState(() {
                      _library = library;
                    });
                  },
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
