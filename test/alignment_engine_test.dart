import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/alignment/alignment_engine.dart';

/// 对齐引擎单测（纯本地字符对齐，不依赖 camera / speech_to_text 插件）。
/// 覆盖：全对、错字、跳词、重复、多段落，外加重置回退与空识别。
void main() {
  test('cumulative follow resumes after skipping a full sentence', () {
    final engine = AlignmentEngine('先简单做个自我介绍。中间这句话可以完全跳过去。接下来讲拍摄的技巧。');
    expect(engine.updateCumulative('先简单做个自我介绍').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍接下来').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍接下来讲拍').readPrefix, 26);
  });

  test('cumulative follow resumes after skipping a whole paragraph', () {
    final engine = AlignmentEngine('先简单做个自我介绍。跳过第一句。跳过第二句。跳过第三句。最后讲拍摄的技巧。');
    expect(engine.updateCumulative('先简单做个自我介绍').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍最后讲').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍最后讲拍摄').readPrefix, 29);
  });

  test('cumulative follow resumes after skipping a sentence with a misread start', () {
    // 跳句后新句开头一两个字被 ASR 念走样（接 -> 今），跟随仍要越过被跳过的句。
    final engine = AlignmentEngine('先简单做个自我介绍。中间这句话可以完全跳过去。接下来讲拍摄的技巧。');
    expect(engine.updateCumulative('先简单做个自我介绍').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍今下来讲拍摄的技巧').readPrefix, 30);
  });

  test('cumulative follow resumes after skipping two sentences with a misread start', () {
    final engine = AlignmentEngine('先简单做个自我介绍。跳过第一句。跳过第二句。接下来讲拍摄的技巧。');
    expect(engine.updateCumulative('先简单做个自我介绍').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍今下来讲拍摄的技巧').readPrefix, 28);
  });

  test('cumulative follow resumes when reading starts mid-sentence after a skip', () {
    // 直接从“讲”开始念第三句，句首“接下来”没念，跟随仍要越过被跳过的句。
    final engine = AlignmentEngine('先简单做个自我介绍。中间这句话可以完全跳过去。接下来讲拍摄的技巧。');
    expect(engine.updateCumulative('先简单做个自我介绍').readPrefix, 9);
    expect(engine.updateCumulative('先简单做个自我介绍讲拍摄的技巧').readPrefix, 30);
  });

  test('cumulative follow recovers from an off-script phrase in a long sentence', () {
    final engine = AlignmentEngine('大家好今天我们一起聊聊最近拍摄视频的几个小技巧');
    expect(engine.updateCumulative('大家好').readPrefix, 3);
    expect(engine.updateCumulative('大家好刚才说错了').readPrefix, 3);
    expect(engine.updateCumulative('大家好刚才说错了今天我们').readPrefix, 7);
  });

  test('cumulative follow crosses a misread sentence ending', () {
    final engine = AlignmentEngine('大家好。欢迎来到我的频道。');
    expect(engine.updateCumulative('大家坏').readPrefix, 2);
    expect(engine.updateCumulative('大家坏欢迎来到').readPrefix, 7);
  });

  test('cumulative results advance in the next sentence without waiting', () {
    final engine = AlignmentEngine('大家好。欢迎来到我的自拍介绍。');
    expect(engine.updateCumulative('大家好').readPrefix, 3);
    expect(engine.updateCumulative('大家好欢').readPrefix, 4);
    expect(engine.updateCumulative('大家好欢迎来').readPrefix, 6);
    engine.beginSpeechSession();
    expect(engine.updateCumulative('到').readPrefix, 7);
  });

  test('cumulative results recover promptly after a misrecognized word', () {
    final engine = AlignmentEngine('大家好欢迎来到我的自拍介绍');
    expect(engine.updateCumulative('大家').readPrefix, 2);
    expect(engine.updateCumulative('大家号欢迎').readPrefix, 5);
    expect(engine.updateCumulative('大家号欢迎来').readPrefix, 6);
  });

  test('short cumulative partials advance one character at a time', () {
    final engine = AlignmentEngine('大家好欢迎来到我的自拍介绍');
    expect(engine.update('大').readPrefix, 1);
    expect(engine.update('大家').readPrefix, 2);
    expect(engine.update('大家好').readPrefix, 3);
    expect(engine.update('大家').readPrefix, 3);
  });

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

  // 英文长句：误识别 + 中途修订 + 缩写（I'll / Let's）都不应卡住跟随，
  // 每条累计 partial 都要往前推进，最后读完整段。
  test('english cumulative follow survives errors revisions contractions',
      () {
    const prompt =
        'Hi everyone, welcome to my channel, and thanks for stopping by. '
        'Today I want to share why I started making videos. '
        'I have always loved recording everyday life: the places I visit, '
        'the stories I hear, and the people I meet along the way. '
        'For me, filming is not only about keeping memories, but also about sharing them. '
        'If you enjoy this, follow along, and I will see you in the next one. '
        'Let us grow together.';
    final engine = AlignmentEngine(prompt);
    final partials = <String>[
      'Hi everyone welcome to my chennel',
      'Hi everyone welcome to my channel and thanks for stopping by',
      'Hi everyone welcome to my channel and thanks for stopping by today I want to share why I study',
      // ASR 回头修订 study -> started making videos（长度变化）。
      'Hi everyone welcome to my channel and thanks for stopping by today I want to share why I started making videos',
      'Hi everyone welcome to my channel and thanks for stopping by today I want to share why I started making videos I have always loved recording every day life the places I visit the stories I here',
      'Hi everyone welcome to my channel and thanks for stopping by today I want to share why I started making videos I have always loved recording every day life the places I visit the stories I hear and the people I meet along the way for me feeling is not only about keeping memories',
      'Hi everyone welcome to my channel and thanks for stopping by today I want to share why I started making videos I have always loved recording every day life the places I visit the stories I hear and the people I meet along the way for me filming is not only about keeping memories but also about sharing them',
      "Hi everyone welcome to my channel and thanks for stopping by today I want to share why I started making videos I have always loved recording every day life the places I visit the stories I hear and the people I meet along the way for me filming is not only about keeping memories but also about sharing them if you enjoy this follow along and I'll see you in the next one",
      "Hi everyone welcome to my channel and thanks for stopping by today I want to share why I started making videos I have always loved recording every day life the places I visit the stories I hear and the people I meet along the way for me filming is not only about keeping memories but also about sharing them if you enjoy this follow along and I'll see you in the next one let's grow together",
    ];
    var prev = 0;
    for (final partial in partials) {
      final read = engine.updateCumulative(partial).readPrefix;
      expect(read, greaterThan(prev), reason: 'stalled at: $partial');
      prev = read;
    }
    expect(engine.readPrefix, engine.targetCount);
  });

  // 提示词写缩写、ASR 出全称（或反过来）也要对上。
  test('contractions match expanded forms both ways', () {
    final engine = AlignmentEngine("I'm happy and I can't wait. Let's go.");
    final result = engine.updateCumulative(
      'I am happy and I cannot wait let us go',
    );
    expect(result.readPrefix, engine.targetCount);
  });
}
