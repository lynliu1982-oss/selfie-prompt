import 'package:flutter/material.dart';

import 'prompt_text_model.dart';

/// 强调紫（UI 规格 #7C5CFF）。
const Color kAccentPurple = Color(0xFF7C5CFF);

/// 提示词句列表：按句切割渲染三态。
///
/// 三态（按句粒度，句内已读字符灰化由对齐引擎前缀保证）：
/// - 已读：白色 40% 透明度，不可回退（除重来）
/// - 当前行：白色 + 左侧 3px 紫色竖条，整行高亮
/// - 未读：白色 100%
class PromptSentenceList extends StatelessWidget {
  final PromptTextModel model;
  final double fontSize;
  final Color unreadColor;
  final Color readColor;
  final Color currentColor;

  const PromptSentenceList({
    super.key,
    required this.model,
    this.fontSize = 18,
    this.unreadColor = Colors.white,
    this.readColor = const Color(0x66FFFFFF), // rgba(255,255,255,0.4)
    this.currentColor = Colors.white,
  });

  /// 单行高度（行距约 1.6 倍字号），供滚动控制器定位使用。
  double get lineHeight => fontSize * 1.6;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < model.segments.length; i++)
          _SentenceRow(
            segment: model.segments[i],
            state: model.stateOf(model.segments[i]),
            fontSize: fontSize,
            lineHeight: lineHeight,
            unreadColor: unreadColor,
            readColor: readColor,
            currentColor: currentColor,
          ),
      ],
    );
  }
}

class _SentenceRow extends StatelessWidget {
  final PromptSegment segment;
  final PromptCharState state;
  final double fontSize;
  final double lineHeight;
  final Color unreadColor;
  final Color readColor;
  final Color currentColor;

  const _SentenceRow({
    required this.segment,
    required this.state,
    required this.fontSize,
    required this.lineHeight,
    required this.unreadColor,
    required this.readColor,
    required this.currentColor,
  });

  Color get _color {
    switch (state) {
      case PromptCharState.read:
        return readColor;
      case PromptCharState.current:
        return currentColor;
      case PromptCharState.unread:
        return unreadColor;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCurrent = state == PromptCharState.current;
    return Container(
      constraints: BoxConstraints(minHeight: lineHeight),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 3,
            height: lineHeight,
            color: isCurrent ? kAccentPurple : Colors.transparent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              segment.text,
              textAlign: TextAlign.left,
              style: TextStyle(
                color: _color,
                fontSize: fontSize,
                height: 1.6,
                fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
