import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:selfie_prompt_demo/prompt/panel_geometry.dart';
import 'package:selfie_prompt_demo/prompt/prompt_text_model.dart';
import 'package:selfie_prompt_demo/prompt/prompt_text_view.dart';

/// 构建 66 两处修正：
///  - 提示词全部默认粗体，只变颜色不变粗细，英文换行不跳；
///  - 右上角标拉大小时底部基线不变，往上拉从上面长高。
void main() {
  testWidgets('全部句子粗体，推进一句后每句高度不变', (tester) async {
    final model = PromptTextModel(
      'Hi everyone, welcome to my channel, and thanks for stopping by. '
      'Today I want to share why I started making videos with you. '
      'I have always loved recording everyday life and sharing it.',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: ListenableBuilder(
              listenable: model,
              builder: (context, _) => PromptSentenceList(
                model: model,
                fontSize: 20,
              ),
            ),
          ),
        ),
      ),
    );

    List<Size> sentenceSizes() => [
          for (var i = 0; i < 3; i++)
            tester.getSize(find.byType(Text).at(i)),
        ];

    for (var i = 0; i < 3; i++) {
      final text = tester.widget<Text>(find.byType(Text).at(i));
      expect(text.style?.fontWeight, FontWeight.bold, reason: '句 $i');
      // 句首不留空格，第二句起不右缩。
      expect(text.textSpan?.toPlainText(), isNot(startsWith(' ')));
    }
    final before = sentenceSizes();

    model.advanceManually();
    await tester.pump();

    for (var i = 0; i < 3; i++) {
      final text = tester.widget<Text>(find.byType(Text).at(i));
      expect(text.style?.fontWeight, FontWeight.bold, reason: '推进后句 $i');
    }
    expect(sentenceSizes(), before);
  });

  group('右上角标拉大小，底部基线不变', () {
    const rect = Rect.fromLTWH(12, 300, 300, 200); // 底沿 500

    test('往上拉：从上面长高，底沿不动', () {
      final resized = resizeBoardFromTopRight(
        rect,
        const Offset(20, -80),
        maxWidth: 390,
      );
      expect(resized.left, 12);
      expect(resized.top, 220);
      expect(resized.width, 320);
      expect(resized.height, 280);
      expect(resized.bottom, rect.bottom);
    });

    test('往下拉：从上面变矮，最矮 160，底沿不动', () {
      final resized = resizeBoardFromTopRight(
        rect,
        const Offset(0, 1000),
        maxWidth: 390,
      );
      expect(resized.top, 340);
      expect(resized.height, 160);
      expect(resized.bottom, rect.bottom);
    });

    test('往上拉到顶：上沿停在 0，底沿不动', () {
      final resized = resizeBoardFromTopRight(
        rect,
        const Offset(0, -1000),
        maxWidth: 390,
      );
      expect(resized.top, 0);
      expect(resized.height, 500);
      expect(resized.bottom, rect.bottom);
    });
  });
}
