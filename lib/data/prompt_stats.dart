import '../i18n/app_strings.dart';

/// Counts the script body only. Pauses are included in the assumed reading rates.
class PromptStats {
  final int sentences;
  final int characters;
  final int words;
  final int seconds;
  const PromptStats._(this.sentences, this.characters, this.words, this.seconds);

  static final _end = RegExp(r'[。！？!?؟.\n；;]+');
  static final _cjk = RegExp(
    r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー]',
    unicode: true,
  );
  static final _kana = RegExp(r'[\p{Script=Hiragana}\p{Script=Katakana}]', unicode: true);
  static final _word = RegExp(
    r"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’-][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*",
    unicode: true,
  );
  static const _wordsPerMinute = {
    'en': 140, 'de': 125, 'es': 155, 'fr': 145, 'pt': 145,
    'ko': 110, 'ru': 125, 'ar': 130,
  };

  static int sentenceCount(String body) =>
      _end.split(body).where(_word.hasMatch).length;

  factory PromptStats.measure(String body, String lang) {
    var sentences = 0;
    var characters = 0;
    var words = 0;
    for (final piece in body.split(_end)) {
      final chars = _cjk.allMatches(piece).length;
      final count = _word.allMatches(chars == 0 ? piece : piece.replaceAll(_cjk, ' ')).length;
      if (chars + count == 0) continue;
      sentences++;
      characters += chars;
      words += count;
    }
    final charsPerMinute = lang == 'ja' || _kana.hasMatch(body) ? 300 : 250;
    final wordsPerMinute = _wordsPerMinute[lang] ?? 140;
    final denominator = charsPerMinute * wordsPerMinute;
    final numerator = 60 * (characters * wordsPerMinute + words * charsPerMinute);
    return PromptStats._(sentences, characters, words,
        (numerator + denominator - 1) ~/ denominator);
  }

  String get duration {
    String two(int n) => n.toString().padLeft(2, '0');
    final hours = seconds ~/ 3600;
    final clock = '${two((seconds ~/ 60) % 60)}:${two(seconds % 60)}';
    return hours == 0 ? clock : '${two(hours)}:$clock';
  }

  String label(String lang) {
    String t(String key) => AppStrings.text(lang, key, {
      'n': sentences.toString(), 'c': characters.toString(),
      'w': words.toString(), 'time': duration,
    });
    final characterDefault = lang == 'zh' || lang == 'zh-Hant' || lang == 'ja';
    return [
      t(lang == 'en' && sentences == 1 ? 'singleSentence' : 'sentenceCount'),
      if (characters > 0 || (words == 0 && characterDefault))
        t(lang == 'en' && characters == 1 ? 'singleCharacter' : 'scriptCharacters'),
      if (words > 0 || (characters == 0 && !characterDefault))
        t(lang == 'en' && words == 1 ? 'singleWord' : 'scriptWords'),
      t('estimatedReading'),
    ].join(' · ');
  }
}
