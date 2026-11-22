import 'package:flutter_test/flutter_test.dart';
import 'package:selfie_prompt_demo/capture/record_format.dart';

void main() {
  test('计时格式：分:秒.十分之一秒', () {
    expect(formatRecordElapsed(Duration.zero), '00:00.0');
    expect(formatRecordElapsed(const Duration(seconds: 3, milliseconds: 500)), '00:03.5');
    expect(formatRecordElapsed(const Duration(minutes: 1, seconds: 2, milliseconds: 700)), '01:02.7');
    expect(formatRecordElapsed(const Duration(seconds: 65)), '01:05.0');
  });

  test('文件大小折算', () {
    expect(formatFileSize(null), '未知大小');
    expect(formatFileSize(512), '512 B');
    expect(formatFileSize(2048), '2.0 KB');
    expect(formatFileSize(1024 * 1024 * 3), '3.0 MB');
  });
}
