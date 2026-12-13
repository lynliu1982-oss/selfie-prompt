/// 文本归一化器（纯 Dart，可脱离语音 / 插件独立单测）。
///
/// 对齐前对「目标提示词」与「ASR 识别结果」做同一套归一化，消除无关差异：
/// - 忽略大小写
/// - 忽略空格 / 换行 / 制表符 / 回车
/// - 忽略中英文标点与符号
/// - 阿拉伯数字基础归一为中文数字（如 `3` -> `三`），便于与口语「三」匹配
/// - 英文缩写展开（`I'm` -> `iam`、`let's` -> `letus`）：提示词写缩写、
///   ASR 出全称（或反过来）时也能对上，不再卡在缩写处跟不上。
library;

class TextNormalizer {
  static const Map<String, String> _digitMap = {
    '0': '零', '1': '一', '2': '二', '3': '三', '4': '四',
    '5': '五', '6': '六', '7': '七', '8': '八', '9': '九',
  };

  /// 常见英文缩写 → 展开形（小写、直撇号）。两边都展开后再去标点，
  /// 展开形与全称的归一化结果一致。
  static const Map<String, String> _contractions = {
    "i'm": 'i am',
    "i'll": 'i will',
    "i've": 'i have',
    "i'd": 'i would',
    "let's": 'let us',
    "don't": 'do not',
    "can't": 'cannot',
    "won't": 'will not',
    "isn't": 'is not',
    "aren't": 'are not',
    "didn't": 'did not',
    "doesn't": 'does not',
    "couldn't": 'could not',
    "shouldn't": 'should not',
    "wouldn't": 'would not',
    "hasn't": 'has not',
    "haven't": 'have not',
    "wasn't": 'was not',
    "weren't": 'were not',
    "it's": 'it is',
    "that's": 'that is',
    "there's": 'there is',
    "here's": 'here is',
    "what's": 'what is',
    "you're": 'you are',
    "we're": 'we are',
    "they're": 'they are',
    "you'll": 'you will',
    "we'll": 'we will',
    "they'll": 'they will',
    "you've": 'you have',
    "we've": 'we have',
    "they've": 'they have',
    "gonna": 'going to',
    "wanna": 'want to',
  };

  static final RegExp _punctuation = RegExp(r'[\p{P}\p{S}]', unicode: true);
  static final RegExp _word = RegExp(r"[a-z]+(?:'[a-z]+)?");

  /// 返回归一化后的字符列表（对齐引擎内部使用）。
  static List<String> normalize(String text) {
    var lower = text.toLowerCase().replaceAll('’', "'");
    // 缩写展开须在去标点之前按整词替换；can not 与 cannot 统一。
    lower = lower.replaceAllMapped(
      _word,
      (m) => _contractions[m.group(0)] ?? m.group(0)!,
    );
    lower = lower.replaceAll('can not', 'cannot');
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
