import 'dart:async';

import 'package:flutter/foundation.dart';

import 'native_capture.dart';

/// 识别状态（仅用于提词页验证卡片，不参与识别与滚动逻辑）。
enum InspectionStatus { idle, listening, stopped }

/// 提词页「识别实时内容（验证用）」观察器：只读 capture 事件流，不发起任何识别 / 录制动作。
class RecognitionInspector {
  RecognitionInspector({NativeCaptureService? capture, this.eventsOverride})
      : _capture = capture ?? NativeCaptureService();

  final NativeCaptureService _capture;

  /// 测试可注入事件流；生产为空，走 capture 通道事件流。
  final Stream<CaptureEvent>? eventsOverride;
  StreamSubscription<CaptureEvent>? _sub;

  /// 状态变化回调（首页据此刷新）。
  VoidCallback? onChanged;

  InspectionStatus status = InspectionStatus.idle;
  final List<String> partialTexts = [];
  int taps = 0;
  int buffers = 0;
  int partialCount = 0;
  String? lastErrorCode;

  /// 订阅事件流；重复订阅先取消旧的。
  void start() {
    _sub?.cancel();
    final stream = eventsOverride ?? _capture.events();
    _sub = stream.listen(_onEvent);
  }

  /// 进首页即自动开端侧识别；失败按现有错误码记到状态行，不静默。
  Future<void> beginRecognition() async {
    try {
      await _capture.startRecognition();
      status = InspectionStatus.listening;
    } catch (e) {
      markError(e is NativeCaptureException ? e.code : 'channel_error');
      return;
    }
    onChanged?.call();
  }

  /// 记录一次调用失败的错误码（method 抛出与事件 error 共用）。
  void markError(String code) {
    status = InspectionStatus.stopped;
    lastErrorCode = code;
    onChanged?.call();
  }

  /// 状态行文案。
  String get statusLabel {
    switch (status) {
      case InspectionStatus.idle:
        return '未开始';
      case InspectionStatus.listening:
        return '识别中';
      case InspectionStatus.stopped:
        return '已停止';
    }
  }

  /// 结束后三分支结论标题；仍在识别或尚未发生事件时返回 null，不提前下结论。
  String? get outcomeTitle {
    if (status != InspectionStatus.stopped) return null;
    final noEvent = taps == 0 && partialCount == 0 && lastErrorCode == null;
    if (noEvent) return null;
    if (taps == 0) {
      return '没有接收到麦克风音频，请检查麦克风权限或是否被其他 App 占用';
    }
    if (partialCount == 0) {
      return '已收到音频但没有识别出内容，可能是端侧中文听写模型未下载，'
          '请到 设置 → 通用 → 键盘 → 听写 打开并下载中文';
    }
    return '识别超时，请重试';
  }

  /// 结论依据小字：音频块数 / 结果次数 / 最近错误码。
  String get outcomeDetail =>
      '音频块 $taps · 结果 $partialCount 次 · 错误码：${lastErrorCode ?? '无'}';

  void _onEvent(CaptureEvent event) {
    switch (event) {
      case RecognitionEvent(:final text, :final isFinal, :final taps, :final buffers):
        if (taps > 0) this.taps = taps;
        if (buffers > 0) this.buffers = buffers;
        if (!isFinal) {
          status = InspectionStatus.listening;
          if (text.trim().isNotEmpty) {
            partialTexts.add(text.trim());
            partialCount++;
          }
        } else {
          status = InspectionStatus.stopped;
        }
      case RecognitionInfoEvent():
        status = InspectionStatus.listening;
      case RecognitionDiagEvent(:final event, :final fields):
        final t = fields['taps'];
        final b = fields['buffers'];
        if (t is num) taps = t.toInt();
        if (b is num) buffers = b.toInt();
        if (event == 'recognition_start_requested' || event == 'recognition_ready') {
          status = InspectionStatus.listening;
        } else if (event == 'recognition_end') {
          status = InspectionStatus.stopped;
        } else if (event == 'recognition_failed') {
          status = InspectionStatus.stopped;
          lastErrorCode = fields['code']?.toString() ?? 'recognition_failed';
        }
      case CaptureErrorEvent(:final code):
        status = InspectionStatus.stopped;
        lastErrorCode = code;
      case RecordingStateEvent():
        break;
      case AudioLevelEvent():
        break;
    }
    onChanged?.call();
  }

  /// 点卡片清空重来。
  void reset() {
    status = InspectionStatus.idle;
    partialTexts.clear();
    taps = 0;
    buffers = 0;
    partialCount = 0;
    lastErrorCode = null;
    onChanged?.call();
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }
}
