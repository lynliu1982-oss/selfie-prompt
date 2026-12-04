import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

/// 提示词自动滚动控制器。
///
/// 职责：
/// - 按当前朗读索引驱动滚动，把当前句整行停在视口正中间；
/// - 用户手动拖动期间暂停自动滚动，松手后暂停 [pauseDuration]（默认 2.5 秒）
///   再对齐恢复，恢复时平滑滚动，不跳飞；
/// - 暴露底层 [ScrollController] 供滚动视图绑定。
class PromptScrollController {
  final ScrollController scrollController = ScrollController();

  /// 手动拖动后恢复自动滚动的暂停时长。
  final Duration pauseDuration;

  bool _userDragging = false;
  DateTime? _resumeAt;

  PromptScrollController({
    this.pauseDuration = const Duration(milliseconds: 2500),
  });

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

  /// 按当前句的实际布局位置滚动：把当前句整行停在视口正中间。
  void alignTo(RenderObject row) {
    if (autoScrollPaused) return;
    if (!scrollController.hasClients) return;

    final position = scrollController.position;
    final viewport = RenderAbstractViewport.maybeOf(row);
    if (viewport == null) return;
    final rowTop = viewport.getOffsetToReveal(row, 0).offset;
    // 行高取该行的实际渲染高度；目标 = 行顶偏移 - 视口一半 + 行高一半，
    // 让当前句整行落在提词板正中间（字幕从中间往上滚）。
    final rowHeight = row is RenderBox ? row.size.height : 0.0;
    final target =
        rowTop - position.viewportDimension / 2 + rowHeight / 2;
    final clamped = target.clamp(0.0, position.maxScrollExtent);

    if ((position.pixels - clamped).abs() < 1.0) return;
    // 平滑跟进：900ms + 两头缓（easeInOut），起步慢、落点慢，
    // 不像 500ms easeOut 那样起步就冲、像一下切到下一行。
    // 新调用打断进行中的动画时，animateTo 从当前位置重新起步，
    // 不抖、不回弹；逐句触发，不做连续进度跟进（无词级进度可接）。
    scrollController.animateTo(
      clamped,
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeInOut,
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
