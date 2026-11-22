import 'dart:async';

import 'package:flutter/foundation.dart';

import 'native_capture.dart';

/// 识别状态（仅用于首页临时观察卡片，不参与识别与滚动逻辑）。
enum InspectionStatus { idle, listening, stopped }

/// 首页「识别实时结果（临时）」观察器：只读 capture 事件流，不发起任何识别 / 录制动作。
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
