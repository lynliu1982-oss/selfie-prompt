import 'package:flutter/foundation.dart';

import '../alignment/alignment_engine.dart';
import '../alignment/text_normalizer.dart';

/// 提示词字符 / 分句三态。
enum PromptCharState { unread, current, read }

/// 分句单元（保留原始文本用于展示，记录归一化起止索引用于状态判定）。
class PromptSegment {
  final String text;
  final int normStart;
  final int normEnd;

  const PromptSegment({
    required this.text,
    required this.normStart,
    required this.normEnd,
  });

  int get normalizedLength => normEnd - normStart;
}

/// 提示词文本状态模型。
///
/// 持有对齐引擎，对外暴露已读前缀 / 当前索引；已读不可回退，除非 [reset]。
/// 语音不可用时可走 [advanceManually] 逐句手动推进。
class PromptTextModel extends ChangeNotifier {
  final String fullText;
  final List<PromptSegment> segments;
  final AlignmentEngine _engine;

  int readPrefix = 0;
  int currentIndex = 0;

  PromptTextModel(this.fullText)
      : _engine = AlignmentEngine(fullText),
        segments = _buildSegments(fullText);

  int get targetCount => _engine.targetCount;

  /// 当前所在句下标（0 起），用于左上角「03/08」进度。
  int get currentSegmentIndex {
    for (var i = 0; i < segments.length; i++) {
      if (segments[i].normEnd > readPrefix) return i;
    }
    return segments.isEmpty ? 0 : segments.length - 1;
  }

  /// 总句数。
  int get totalSegments => segments.length;

  /// 整体朗读进度 0..1。
  double get progress =>
      targetCount == 0 ? 0 : readPrefix / targetCount;

  /// 用最新识别文本驱动对齐。
  void beginSpeechSession() => _engine.beginSpeechSession();

  void updateFromSpeech(String recognized, {bool cumulative = false}) {
    final result = cumulative
        ? _engine.updateCumulative(recognized)
        : _engine.update(recognized);
    readPrefix = result.readPrefix;
    currentIndex = result.currentIndex;
    notifyListeners();
  }

  /// 手动逐句推进：把当前所在句整段标记为已读（降级模式使用）。
  void advanceManually() {
    for (final segment in segments) {
      if (segment.normEnd > readPrefix) {
        readPrefix = segment.normEnd;
        currentIndex = (readPrefix - 1).clamp(0, targetCount - 1);
        notifyListeners();
        return;
      }
    }
  }

  /// 重来：清空已读进度。
  void reset() {
    _engine.reset();
    readPrefix = 0;
    currentIndex = 0;
    notifyListeners();
  }

  PromptCharState stateOf(PromptSegment segment) {
    if (segment.normEnd <= readPrefix) return PromptCharState.read;
    final inCurrent = currentIndex >= segment.normStart &&
        currentIndex < segment.normEnd;
    final crossing =
        segment.normStart < readPrefix && readPrefix <= segment.normEnd;
    if (inCurrent || crossing) return PromptCharState.current;
    return PromptCharState.unread;
  }

  static final RegExp _enders = RegExp(r'[。！？!?؟.\n；;]');

  static List<PromptSegment> _buildSegments(String text) {
    final segments = <PromptSegment>[];
    final buffer = StringBuffer();
    var normAcc = 0;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      buffer.write(ch);
      // 连续句末符号（如 "..."、"。\n"）并入同一句，不切出空句。
      final nextIsEnder =
          i + 1 < text.length && _enders.hasMatch(text[i + 1]);
      final isEnd =
          (_enders.hasMatch(ch) && !nextIsEnder) || i == text.length - 1;
      if (isEnd) {
        final piece = buffer.toString();
        final len = TextNormalizer.normalize(piece).length;
        segments.add(PromptSegment(
          text: piece,
          normStart: normAcc,
          normEnd: normAcc + len,
        ));
        normAcc += len;
        buffer.clear();
      }
    }
    return segments;
  }
}
