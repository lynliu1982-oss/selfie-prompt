import 'package:flutter/widgets.dart';

/// 提示词自动滚动控制器。
///
/// 职责：
/// - 按当前朗读索引驱动滚动，把当前句停在视口约 1/3 高度处；
/// - 用户手动拖动期间暂停自动滚动，松手后暂停 [pauseDuration]（默认 2.5 秒）
///   再对齐恢复，恢复时平滑滚动，不跳飞；
/// - 暴露底层 [ScrollController] 供滚动视图绑定。
class PromptScrollController {
  final ScrollController scrollController = ScrollController();

  /// 手动拖动后恢复自动滚动的暂停时长。
  final Duration pauseDuration;

  bool _userDragging = false;
  DateTime? _resumeAt;

  PromptScrollController({this.pauseDuration = const Duration(milliseconds: 2500)});

  /// 当前是否应暂停自动滚动。
  bool get autoScrollPaused {
    if (_userDragging) return true;
    final resumeAt = _resumeAt;
    return resumeAt != null && DateTime.now().isBefore(resumeAt);
  }

  /// 绑定到滚动视图的手势回调：拖动开始。
  void handleDragStart(DragStartDetails _) {
    _userDragging = true;
    _resumeAt = null;
  }

  /// 绑定到滚动视图的手势回调：拖动结束。
  void handleDragEnd(DragEndDetails _) {
    _userDragging = false;
    _resumeAt = DateTime.now().add(pauseDuration);
  }

  /// 按当前索引对齐滚动位置。
  ///
  /// [index] 当前朗读索引（归一化字符），[lineHeight] 单行高度，
  /// [viewportHeight] 视口高度；目标位置 = 索引 * 行高 - 视口 1/3。
  void alignTo(
    int index, {
    required double lineHeight,
    required double viewportHeight,
  }) {
    if (autoScrollPaused) return;
    if (!scrollController.hasClients) return;

    final position = scrollController.position;
    final target = index * lineHeight - viewportHeight / 3.0;
    final clamped = target.clamp(0.0, position.maxScrollExtent);

    if ((position.pixels - clamped).abs() < 1.0) return;
    scrollController.animateTo(
      clamped,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// 回到顶部（重来时使用）。
  void jumpToTop() {
    if (scrollController.hasClients) {
      scrollController.jumpTo(0);
    }
  }

  void dispose() {
    scrollController.dispose();
  }
}
