import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// 提示词自动滚动控制器。
///
/// 职责：
/// - 按当前朗读位置连续平滑滚动：目标位置随句内已读比例推进，
///   逐帧向目标靠拢（指数平滑），文字像提词器一样匀速上移，
///   不再整句读完才跳一行；
/// - 用户手动拖动期间暂停自动滚动，松手后暂停 [pauseDuration]（默认 2.5 秒）
///   再平滑滑回朗读位置，不跳飞；
/// - 暴露底层 [ScrollController] 供滚动视图绑定。
class PromptScrollController {
  final ScrollController scrollController = ScrollController();

  /// 手动拖动后恢复自动滚动的暂停时长。
  final Duration pauseDuration;

  bool _userDragging = false;
  DateTime? _resumeAt;

  /// 当前平滑跟随的目标偏移；null 表示尚未定位过。
  double? _target;
  Ticker? _ticker;
  Duration? _lastTickElapsed;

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
    // 暂停期满后逐帧检查会自己滑回；先把 ticker 唤醒等着。
    _ensureTicker();
  }

  /// 跟随到当前句内的朗读位置：[fraction] 为该句已读比例（0..1），
  /// 把正在读的那一行停在视口正中间（固定黄标处）。
  /// 每次朗读进度变化都调用，目标小步前移，逐帧平滑靠拢。
  void followTo(RenderObject row, double fraction, double lineHeight) {
    if (!scrollController.hasClients) return;
    final position = scrollController.position;
    final viewport = RenderAbstractViewport.maybeOf(row);
    if (viewport == null) return;
    final rowTop = viewport.getOffsetToReveal(row, 0).offset;
    final rowHeight = row is RenderBox ? row.size.height : lineHeight;
    final clampedFraction = fraction.clamp(0.0, 1.0);
    final target = rowTop +
        rowHeight * clampedFraction -
        position.viewportDimension / 2 +
        lineHeight / 2;
    final clamped = target.clamp(0.0, position.maxScrollExtent);

    if (_target == null) {
      // 首次定位直接到位，不从顶部滑下来。
      _target = clamped;
      if ((position.pixels - clamped).abs() >= 1.0) {
        scrollController.jumpTo(clamped);
      }
      return;
    }
    _target = clamped;
    _ensureTicker();
  }

  /// 停止跟随（关闭自动滚动时调用），停在当前位置。
  void stopFollowing() {
    _target = null;
    _ticker?.stop();
    _lastTickElapsed = null;
  }

  /// 回到顶部（重来时使用）。
  void jumpToTop() {
    _target = null;
    _ticker?.stop();
    _lastTickElapsed = null;
    if (scrollController.hasClients) {
      scrollController.jumpTo(0);
    }
  }

  void _ensureTicker() {
    _ticker ??= Ticker(_onTick);
    if (!_ticker!.isActive) {
      _lastTickElapsed = null;
      _ticker!.start();
    }
  }

  void _onTick(Duration elapsed) {
    final target = _target;
    if (target == null || !scrollController.hasClients) {
      _ticker?.stop();
      _lastTickElapsed = null;
      return;
    }
    final last = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (autoScrollPaused) {
      // 拖动/暂停期间不抢位置；暂停期满后下一帧自然滑回。
      return;
    }
    final position = scrollController.position;
    final diff = target - position.pixels;
    if (diff.abs() < 0.5) {
      if (diff != 0) scrollController.jumpTo(target);
      _ticker?.stop();
      _lastTickElapsed = null;
      return;
    }
    // 指数平滑：时间常数约 280ms，起步跟手、落点不冲；
    // 目标持续小步前移时形成匀速 creep，目标大步跳（跳句/追赶）时
    // 快速但连续地滑过去，不再一帧跳变。
    final dtMs = last == null
        ? 16.0
        : (elapsed - last).inMicroseconds / 1000.0;
    final factor = 1 - math.exp(-dtMs / 280.0);
    scrollController.jumpTo(position.pixels + diff * factor);
  }

  void dispose() {
    _ticker?.dispose();
    scrollController.dispose();
  }
}
