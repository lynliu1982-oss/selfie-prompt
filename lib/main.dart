import 'package:flutter/material.dart';

import 'app/app_theme.dart';
import 'data/prompt_library.dart';
import 'pages/library_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
