import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/alignment/alignment_engine.dart';

/// 对齐引擎单测（纯本地字符对齐，不依赖 camera / speech_to_text 插件）。
/// 覆盖：全对、错字、跳词、重复、多段落，外加重置回退与空识别。
void main() {
  // 1. 全对：识别与目标完全一致，已读前缀应覆盖整段。
  test('perfect match reaches end', () {
    final engine = AlignmentEngine('今天天气真好');
    final result = engine.update('今天天气真好');
    expect(result.readPrefix, engine.targetCount);
    expect(result.currentIndex, engine.targetCount - 1);
  });

  // 2. 错字：单个字识别错误（气->汽），不应卡住整段，进度推进到接近结尾。
  test('typo does not stall progress', () {
    final engine = AlignmentEngine('今天天气真好');
    final result = engine.update('今天天汽真好');
    expect(result.readPrefix, greaterThan(4));
  });

  // 3. 跳词：ASR 漏掉中间词语，已读前缀仍应越过被跳过的位置继续推进。
  test('skipped words are tolerated', () {
    final engine = AlignmentEngine('今天天气真好我们出去玩');
    final result = engine.update('今天真好出去玩');
    expect(result.readPrefix, greaterThan(7));
  });

  // 4. 重复：语音重复开头词语，不应重复计数或卡住，整段仍可读完。
  test('repeated words are tolerated', () {
    final engine = AlignmentEngine('今天天气真好');
    final result = engine.update('今天今天天气真好');
    expect(result.readPrefix, engine.targetCount);
  });

  // 5. 多段落：只读完第一段时，第二段保持未读，前缀停在段落边界。
  test('multi-paragraph prefix stops at boundary', () {
    final engine = AlignmentEngine('第一段内容。第二段内容。');
    final result = engine.update('第一段内容');
    expect(result.readPrefix, 5);
    expect(result.readPrefix, lessThan(engine.targetCount));
  });

  // 6. 重置：进度已读后，reset 回退到 0（用户点「重来」）。
  test('reset rolls back to zero', () {
    final engine = AlignmentEngine('今天天气真好');
    engine.update('今天天气真好');
    expect(engine.readPrefix, engine.targetCount);
    engine.reset();
    expect(engine.readPrefix, 0);
  });

  // 7. 空识别：不推进进度，也不越界。
  test('empty recognition does not advance', () {
    final engine = AlignmentEngine('今天天气真好');
    final result = engine.update('');
    expect(result.readPrefix, 0);
  });
}
