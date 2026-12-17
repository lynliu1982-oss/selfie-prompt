import 'package:flutter/material.dart';

import '../alignment/text_normalizer.dart';
import 'prompt_text_model.dart';

/// 强调黄：当前行左侧竖带（全 App 统一 #F59E0B，与首页“新建提示词”按钮一致）。
const Color kAccentYellow = Color(0xFFF59E0B);

/// 提示词句列表：按句切割渲染三态。
///
/// 句子保留当前行标记，句内按已读字符前缀灰化。
/// 全部句子默认粗体，只用颜色分三态：粗细一变英文宽度就变，
/// 换行会跟着跳，所以粗细全程不变，排版固定。
/// - 已读：白色 40% 透明度，不可回退（除重来）
/// - 当前行：白色，靠提词板上固定黄标定位
/// - 未读：白色 100%
class PromptSentenceList extends StatelessWidget {
  final GlobalKey? currentSentenceKey;
  final PromptTextModel model;
  final double fontSize;
  final Color unreadColor;
  final Color readColor;
  final Color currentColor;

  /// 上下留白（各半个视口高），让第一行和最后一行也能居中；不传则为 0。
  final double centerPadding;

  const PromptSentenceList({
    super.key,
    required this.model,
    this.currentSentenceKey,
    this.fontSize = 18,
    this.unreadColor = Colors.white,
    this.readColor = const Color(0x66FFFFFF), // rgba(255,255,255,0.4)
    this.currentColor = Colors.white,
    this.centerPadding = 0,
  });

  /// 单行高度（行距约 1.6 倍字号），供滚动控制器定位使用。
  double get lineHeight => fontSize * 1.6;

  @override
  Widget build(BuildContext context) {
    final currentSentence = model.currentSegmentIndex;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 上下各留半个视口高，让第一行和最后一行也能居中（配合滚动居中）。
        if (centerPadding > 0) SizedBox(height: centerPadding),
        for (var i = 0; i < model.segments.length; i++)
          if (model.segments[i].text.trim().isEmpty)
            const SizedBox(height: 5)
          else
            _SentenceRow(
              key: i == currentSentence ? currentSentenceKey : null,
              segment: model.segments[i],
              state: model.stateOf(model.segments[i]),
              readCount: model.displayPrefix - model.segments[i].normStart,
              fontSize: fontSize,
              lineHeight: lineHeight,
              unreadColor: unreadColor,
              readColor: readColor,
              currentColor: currentColor,
            ),
        if (centerPadding > 0) SizedBox(height: centerPadding),
      ],
    );
  }
}

class _SentenceRow extends StatefulWidget {
  final PromptSegment segment;
  final PromptCharState state;
  final int readCount;
  final double fontSize;
  final double lineHeight;
  final Color unreadColor;
  final Color readColor;
  final Color currentColor;

  const _SentenceRow({
    super.key,
    required this.segment,
    required this.state,
    required this.readCount,
    required this.fontSize,
    required this.lineHeight,
    required this.unreadColor,
    required this.readColor,
    required this.currentColor,
  });

  @override
  State<_SentenceRow> createState() => _SentenceRowState();
}

class _SentenceRowState extends State<_SentenceRow> {
  Color get _color {
    switch (widget.state) {
      case PromptCharState.read:
        return widget.readColor;
      case PromptCharState.current:
        return widget.currentColor;
      case PromptCharState.unread:
        return widget.unreadColor;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(minHeight: widget.lineHeight),
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 黄标已改成提词板上的固定标尺，不再跟句子走；
          // 这里留 3px 透明占位，文字横坐标不动。
          Container(
            width: 3,
            height: widget.lineHeight,
            color: Colors.transparent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              _textSpan(),
              textAlign: TextAlign.left,
              style: TextStyle(
                color: _color,
                fontSize: widget.fontSize,
                height: 1.6,
                // 全部默认粗体：只变颜色不变粗细，英文换行不跳。
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  TextSpan _textSpan() {
    // 句首空格（英文句号后的空格）也去掉，不然第二句起整体右缩一格。
    final text = widget.segment.text.trim();
    if (widget.state != PromptCharState.current || widget.readCount <= 0) {
      return TextSpan(text: text);
    }
    final boundary = _boundary(text);
    return TextSpan(
      children: [
        TextSpan(
          text: text.substring(0, boundary),
          style: TextStyle(color: widget.readColor),
        ),
        TextSpan(text: text.substring(boundary)),
      ],
    );
  }

  String? _cachedText;
  int? _cachedCount;
  int _cachedBoundary = 0;

  int _boundary(String text) {
    if (_cachedText == text && _cachedCount == widget.readCount) {
      return _cachedBoundary;
    }
    var boundary = _cachedText == text && (_cachedCount ?? 0) < widget.readCount
        ? _cachedBoundary
        : 0;
    for (final rune in text.substring(boundary).runes) {
      final character = String.fromCharCode(rune);
      // 按前缀整体归一化计数：英文缩写展开（I'm -> iam）后逐字计数会对不齐。
      final count =
          TextNormalizer.normalize(text.substring(0, boundary + character.length))
              .length;
      if (count > widget.readCount) break;
      boundary += character.length;
    }
    _cachedText = text;
    _cachedCount = widget.readCount;
    _cachedBoundary = boundary;
    return boundary;
  }
}
