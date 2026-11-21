/// 文本归一化器（纯 Dart，可脱离语音 / 插件独立单测）。
///
/// 对齐前对「目标提示词」与「ASR 识别结果」做同一套归一化，消除无关差异：
/// - 忽略大小写
/// - 忽略空格 / 换行 / 制表符 / 回车
/// - 忽略中英文标点与符号
/// - 阿拉伯数字基础归一为中文数字（如 `3` -> `三`），便于与口语「三」匹配
library;

class TextNormalizer {
  static const Map<String, String> _digitMap = {
    '0': '零', '1': '一', '2': '二', '3': '三', '4': '四',
    '5': '五', '6': '六', '7': '七', '8': '八', '9': '九',
  };

  static final RegExp _punctuation = RegExp(r'[\p{P}\p{S}]', unicode: true);

  /// 返回归一化后的字符列表（对齐引擎内部使用）。
  static List<String> normalize(String text) {
    final lower = text.toLowerCase();
    final result = <String>[];
    for (final ch in lower.split('')) {
      if (ch == ' ' || ch == '\n' || ch == '\t' || ch == '\r') continue;
      if (_punctuation.hasMatch(ch)) continue;
      result.add(_digitMap[ch] ?? ch);
    }
    return result;
  }

  /// 返回归一化后的字符串（便于调试 / 断言）。
  static String normalizedString(String text) => normalize(text).join();
}
