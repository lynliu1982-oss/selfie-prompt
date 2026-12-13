import 'text_normalizer.dart';

/// 一次对齐的结果。
class AlignmentResult {
  /// 已读前缀长度（归一化字符数），单调不减；`0..<targetCount`。
  final int readPrefix;

  /// 当前朗读位置（归一化字符索引），用于高亮与自动滚动定位。
  final int currentIndex;

  const AlignmentResult({required this.readPrefix, required this.currentIndex});
}

/// 本地字符级文本对齐引擎（纯 Dart，不依赖语音 / 采集插件，可独立单测）。
///
/// 职责：把 ASR 识别出的文本对齐到目标提示词，输出「已读前缀索引」。
///
/// 设计要点：
/// - 先按句末标点 / 换行分句，每次只对齐「当前句」，整句匹配达标后再进入下一句，
///   避免重复子串漂移到后一段；
/// - 句内用 LCS（最长公共子序列）做容错对齐：容忍错字、跳词、重复；
/// - 滚动窗口：句内只在「当前已读偏移」之后的有限窗口内匹配；
/// - 覆盖率门槛：窗口内被命中字符占比过低时认为识别跑偏，不推进进度；
/// - 已读前缀单调不减，只有显式 [reset] 才回退（对应用户点「重来」）。
class AlignmentEngine {
  /// 归一化后的分句字符序列。
  final List<List<String>> _segments;

  /// 每个分句在整段归一化文本中的起始索引。
  final List<int> _segmentStart;

  /// 当前分句下标。
  int _segIndex = 0;

  /// 当前分句内已读偏移。
  int _segOffset = 0;
  int _speechOffset = 0;

  /// 上一次累计识别文本（归一化），用于发现 ASR 回头修订已返回的文字。
  List<String>? _lastCumulative;

  /// 向后匹配的窗口大小（归一化字符数）。
  final int windowSize;

  /// 句内被命中字符占比下限，低于该值认为本次识别不可信，不推进进度。
  final double minCoverage;

  AlignmentEngine(
    String targetText, {
    this.windowSize = 40,
    this.minCoverage = 0.4,
  })  : _segments = _splitNormalized(targetText),
        _segmentStart = _segmentStarts(_splitNormalized(targetText));

  /// 归一化目标字符总数。
  int get targetCount =>
      _segmentStart.isEmpty ? 0 : _segmentStart.last + _segments.last.length;

  /// 已读前缀长度（单调不减）。
  int get readPrefix => _currentStart() + _segOffset;

  /// 用最新识别文本（partial 全量或增量均可）更新已读前缀。
  AlignmentResult update(String recognized) {
    final speech = TextNormalizer.normalize(recognized);

    if (speech.isEmpty || _segIndex >= _segments.length) {
      return _result();
    }

    final seg = _segments[_segIndex];
    if (seg.isEmpty) {
      _segIndex++;
      _segOffset = 0;
      return _result();
    }

    final end = seg.length < _segOffset + windowSize
        ? seg.length
        : _segOffset + windowSize;
    final segment = seg.sublist(_segOffset, end);

    // 连续命中的短 partial 立即推进，无需等到句内覆盖率达标。
    var prefix = 0;
    while (prefix < speech.length &&
        prefix < seg.length &&
        speech[prefix] == seg[prefix]) {
      prefix++;
    }
    if (prefix == speech.length && prefix < seg.length) {
      if (prefix > _segOffset) _segOffset = prefix;
      return _result();
    }

    final dp = _lcsTable(speech, segment);
    final pairs = _backtrack(dp, speech, segment);

    if (pairs.isNotEmpty) {
      final matchedTarget = pairs.map((p) => p.t).toSet().length;
      final coverage = matchedTarget / segment.length;
      if (coverage >= minCoverage) {
        final lastLocal =
            pairs.map((p) => p.t).reduce((a, b) => a > b ? a : b);
        _segOffset = _segOffset + lastLocal + 1;
        if (_segOffset >= seg.length) {
          // 当前句读完，进入下一句；本帧不再跨句推进，等待下一次识别结果。
          _segIndex++;
          _segOffset = 0;
        }
      }
    }

    return _result();
  }

  /// Apple 的实时结果包含本次识别会话之前返回的文字。
  AlignmentResult updateCumulative(String recognized) {
    final speech = TextNormalizer.normalize(recognized);

    // ASR 会回头修订已返回的文字（英文 partial 尤其常见：词形改写、
    // 长度变化）。已消费偏移若落在被修订区之后，后面的字符全错位、
    // 跟随会冻住。发现共同前缀短于已消费偏移时，把消费偏移退回
    // 共同前缀处重新对齐（已读进度不回退，靠跳字/锚点重新接上）。
    final last = _lastCumulative;
    if (last != null && _speechOffset > 0) {
      var common = 0;
      while (common < last.length &&
          common < speech.length &&
          last[common] == speech[common]) {
        common++;
      }
      if (common < _speechOffset) _speechOffset = common;
    }
    _lastCumulative = speech;
    while (_speechOffset < speech.length && _segIndex < _segments.length) {
      final segment = _segments[_segIndex];
      if (_segOffset == segment.length) {
        _segIndex++;
        _segOffset = 0;
        continue;
      }

      if (speech[_speechOffset] != segment[_segOffset]) {
        // 两字连续命中允许越过一两个误识别或漏读的字。
        var found = false;
        for (var gap = 1; gap <= 2 && !found; gap++) {
          for (var skipSpeech = 0; skipSpeech <= gap; skipSpeech++) {
            final si = _speechOffset + skipSpeech;
            final ti = _segOffset + gap - skipSpeech;
            if (si + 1 < speech.length &&
                ti + 1 < segment.length &&
                speech[si] == segment[ti] &&
                speech[si + 1] == segment[ti + 1]) {
              _speechOffset = si;
              _segOffset = ti;
              found = true;
              break;
            }
          }
        }
        if (!found) {
          if (!_resumeCumulative(speech, segment)) break;
          continue;
        }
      }
      _speechOffset++;
      _segOffset++;
    }
    return _result();
  }

  bool _resumeCumulative(List<String> speech, List<String> segment) {
    // 拉丁字母文本：一个词就好几个字符，3-4 字锚点太弱（the/ing 到处都是，
    // 容易假命中），40 字窗口也只够约 7 个词。英文等拉丁语种改用
    // 8 字锚点 + 200 字窗口；中文维持 3 字锚点 + 40 字窗口。
    final latin = _isLatinDominant(segment);
    final anchorLength = latin ? 8 : 3;
    final resumeWindow = latin ? 200 : windowSize;
    final lastSpeechStart = speech.length - anchorLength;
    final lastTargetStart = segment.length - anchorLength;
    final targetLimit = (_segOffset + resumeWindow).clamp(0, segment.length);
    for (var target = _segOffset;
        target <= lastTargetStart && target < targetLimit;
        target++) {
      for (var spoken = _speechOffset; spoken <= lastSpeechStart; spoken++) {
        var matched = 0;
        while (matched < anchorLength &&
            speech[spoken + matched] == segment[target + matched]) {
          matched++;
        }
        if (matched == anchorLength) {
          _speechOffset = spoken + anchorLength;
          _segOffset = target + anchorLength;
          return true;
        }
      }
    }

    // 句尾误读用锚点确认。跳过还没读完的句子时用更长的锚点确认。
    // 向后扫后面全部段落：跳一整段（多句）也要能跟上，跳过的段因
    // readPrefix 前移在界面上自动变灰。
    // 锚点不限于后一句的句首：跳句后 ASR 常把新句开头一两个字念走样，
    // 或用户直接从句中起读，只认句首连续锚点就对不上、跟随会停在被跳过的句上。
    // 改为在后一句内任意位置找连续锚点，命中即跳过去。
    final skipAnchor = latin ? 10 : 4;
    final matchLength =
        segment.length - _segOffset <= anchorLength ? anchorLength : skipAnchor;
    for (var nextSentence = _segIndex + 1;
        nextSentence < _segments.length;
        nextSentence++) {
      final next = _segments[nextSentence];
      if (next.isEmpty) continue;
      // 下一句比锚点还短时用整句长度确认（中文至少 3 字、拉丁至少 4 字，
      // 避免假命中）。
      final need = matchLength <= next.length ? matchLength : next.length;
      if (need < (latin ? 4 : 3)) continue;
      for (var target = 0; target + need <= next.length; target++) {
        for (var spoken = _speechOffset;
            spoken <= speech.length - need;
            spoken++) {
          var matched = 0;
          while (matched < need &&
              speech[spoken + matched] == next[target + matched]) {
            matched++;
          }
          if (matched == need) {
            _speechOffset = spoken + matched;
            _segIndex = nextSentence;
            _segOffset = target + matched;
            return true;
          }
        }
      }
    }
    return false;
  }

  /// 该句是否以拉丁字母为主（英文等空格分词语种）。
  static bool _isLatinDominant(List<String> segment) {
    if (segment.isEmpty) return false;
    var latin = 0;
    for (final ch in segment) {
      final code = ch.codeUnitAt(0);
      if (code >= 0x61 && code <= 0x7A) latin++;
    }
    return latin * 2 > segment.length;
  }

  void beginSpeechSession() {
    _speechOffset = 0;
    _lastCumulative = null;
  }

  /// 重置进度（用户点「重来」）。
  void reset() {
    beginSpeechSession();
    _segIndex = 0;
    _segOffset = 0;
  }

  // MARK: - Private

  AlignmentResult _result() {
    final prefix = readPrefix;
    final current = prefix == 0 ? 0 : (prefix - 1).clamp(0, targetCount - 1);
    return AlignmentResult(readPrefix: prefix, currentIndex: current);
  }

  int _currentStart() =>
      _segIndex >= _segmentStart.length ? targetCount : _segmentStart[_segIndex];

  static List<String> _split(String text) =>
      text.split(RegExp(r'[。！？!?؟.\n；;]+'));

  static List<List<String>> _splitNormalized(String text) =>
      _split(text).map(TextNormalizer.normalize).toList();

  static List<int> _segmentStarts(List<List<String>> segments) {
    final starts = <int>[];
    var acc = 0;
    for (final seg in segments) {
      starts.add(acc);
      acc += seg.length;
    }
    return starts;
  }

  List<List<int>> _lcsTable(List<String> a, List<String> b) {
    final dp = List.generate(
      a.length + 1,
      (_) => List<int>.filled(b.length + 1, 0),
    );
    for (var i = 1; i <= a.length; i++) {
      for (var j = 1; j <= b.length; j++) {
        if (a[i - 1] == b[j - 1]) {
          dp[i][j] = dp[i - 1][j - 1] + 1;
        } else {
          dp[i][j] = dp[i - 1][j] >= dp[i][j - 1]
              ? dp[i - 1][j]
              : dp[i][j - 1];
        }
      }
    }
    return dp;
  }

  List<_Pair> _backtrack(List<List<int>> dp, List<String> a, List<String> b) {
    var i = a.length;
    var j = b.length;
    final pairs = <_Pair>[];
    while (i > 0 && j > 0) {
      if (a[i - 1] == b[j - 1]) {
        pairs.add(_Pair(i - 1, j - 1));
        i--;
        j--;
      } else if (dp[i][j - 1] > dp[i - 1][j]) {
        // 平局时优先向左（更早的目标位置）对齐，避免重复子串漂移。
        j--;
      } else {
        i--;
      }
    }
    return pairs;
  }
}

class _Pair {
  final int s;
  final int t;
  const _Pair(this.s, this.t);
}
