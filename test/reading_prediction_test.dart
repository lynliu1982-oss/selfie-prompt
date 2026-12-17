import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/prompt/prompt_text_model.dart';

void main() {
  const script = '今天我们一起测试语速补偿。下一句。';

  test('fast voice leads by at most three without changing alignment', () {
    final model = PromptTextModel(script);
    model.updateFromSpeech('今天', cumulative: true, nowMs: 0);
    model.updateFromSpeech('今天我们', cumulative: true, nowMs: 250);
    model.updateVoiceLevel(0.6, 500);
    expect(model.readPrefix, 4);
    expect(model.displayPrefix, 7);
    model.updateVoiceLevel(0.6, 750);
    expect(model.displayPrefix, 7);
    model.updateFromSpeech('今天我们一起测试', cumulative: true, nowMs: 800);
    expect(model.displayPrefix, 8);
    model.updateVoiceLevel(0.8, 1100);
    expect(model.displayPrefix, model.segments.first.normEnd - 1);
    expect(model.currentSegmentIndex, 0);
    model.reset();
    expect(model.displayPrefix, 0);
  });

  test('no lead on silence, stale speech or session restart', () {
    final model = PromptTextModel(script);
    model.updateFromSpeech('今天', cumulative: true, nowMs: 0);
    model.updateFromSpeech('今天我们', cumulative: true, nowMs: 250);
    model.updateVoiceLevel(0, 480);
    expect(model.displayPrefix, 4);
    model.updateVoiceLevel(0.7, 850);
    expect(model.displayPrefix, 4);
    model.beginSpeechSession();
    model.updateVoiceLevel(0.8, 900);
    expect(model.displayPrefix, model.readPrefix);
  });

  test('slow speech gets a smaller lead', () {
    final model = PromptTextModel(script);
    model.updateFromSpeech('今天', cumulative: true, nowMs: 0);
    model.updateFromSpeech('今天我', cumulative: true, nowMs: 500);
    model.updateVoiceLevel(0.7, 850);
    expect(model.displayPrefix, 4);
    expect(model.readPrefix, 3);
  });
}
