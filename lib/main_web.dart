import 'package:flutter/material.dart';

import 'data/prompt_library.dart';
import 'main.dart';

/// 网页预览入口（Flutter Web）：只跑 UI，不调任何原生功能。
///
/// - 相机预览：`_buildPreview` 在 kIsWeb 时用深色占位画面代替 UiKitView；
/// - 收音条：`NativeCaptureService.events()` 在 kIsWeb 时返回模拟电平流
///   （录制中跳动，停录归零）；
/// - 录制 / 暂停 / 重来 / 切换：原生调用在 kIsWeb 时只改界面状态，
///   不真录音录像、不写文件；
/// - 提词滚动、字号滑轨、齿轮下拉、语言切换：走同一套 UI 代码，与真机一致。
///
/// 注意：这不是发版，不升构建号；`pubspec.yaml` 的 version 一个字不动。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final library = await PromptLibrary.load();
  runApp(SelfiePromptApp(library: library));
}
