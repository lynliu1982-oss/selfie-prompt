import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/capture/record_orientation.dart';
import 'package:selfie_prompt_demo/coordinator/silence_policy.dart';

void main() {
  test('方向角度换算：portrait 0 / landscapeLeft 90 / upsideDown 180 / landscapeRight 270', () {
    expect(OrientationMapping.angleDegrees('portrait'), 0);
    expect(OrientationMapping.angleDegrees('portraitUpsideDown'), 180);
    expect(OrientationMapping.angleDegrees('landscapeLeft'), 90);
    expect(OrientationMapping.angleDegrees('landscapeRight'), 270);
    expect(OrientationMapping.angleDegrees('unknown'), 0);
  });

  test('竖屏判定', () {
    expect(OrientationMapping.isPortrait('portrait'), isTrue);
    expect(OrientationMapping.isPortrait('portraitUpsideDown'), isTrue);
    expect(OrientationMapping.isPortrait('landscapeLeft'), isFalse);
    expect(OrientationMapping.isPortrait('landscapeRight'), isFalse);
  });

  test('静默阈值：8 秒提示，20 秒判定未识别到内容', () {
    expect(SilencePolicy.silentHintSeconds, 8);
    expect(SilencePolicy.silentTooLongSeconds, 20);
  });
}
