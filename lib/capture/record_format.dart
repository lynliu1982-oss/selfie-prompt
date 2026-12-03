// 录像计时与文件大小展示的纯函数（可单测，不依赖原生通道）。
import '../i18n/app_strings.dart';

/// 录制计时文案：`00:03.5`（分:秒.十分之一秒）。
String formatRecordElapsed(Duration elapsed) {
  final minutes = elapsed.inMinutes.toString().padLeft(2, '0');
  final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
  final tenths = (elapsed.inMilliseconds % 1000) ~/ 100;
  return '$minutes:$seconds.$tenths';
}

/// 文件大小折算文案：字节 → `MB` / `KB` / `B`，保留一位小数。
String formatFileSize(int? bytes, [String lang = 'en']) {
  if (bytes == null) return AppStrings.text(lang, 'unknownSize');
  if (bytes >= 1024 * 1024) {
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    final kb = bytes / 1024;
    return '${kb.toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}
