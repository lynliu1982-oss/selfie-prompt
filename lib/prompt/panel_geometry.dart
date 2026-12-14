import 'dart:ui';

/// 提示板右上角标拉大小：右边缘跟手指走改宽度，
/// 上边缘跟手指走改高度，底部基线不动——往上拉从上面长高，
/// 往下拉从上面变矮，底沿始终停在原处（控制面板上方）。
Rect resizeBoardFromTopRight(
  Rect rect,
  Offset delta, {
  required double maxWidth,
}) {
  final width = (rect.width + delta.dx).clamp(240.0, maxWidth);
  final top = (rect.top + delta.dy).clamp(0.0, rect.bottom - 160.0);
  return Rect.fromLTRB(rect.left, top, rect.left + width, rect.bottom);
}
