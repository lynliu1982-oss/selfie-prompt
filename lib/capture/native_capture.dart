import 'dart:async';

import 'package:flutter/services.dart';

/// 原生采集 / 识别侧抛出的异常：携带通道返回的 code 与 message。
class NativeCaptureException implements Exception {
  /// 错误码，与 iOS 原生侧 `FlutterError.code` 一一对应。
  final String code;

  /// 可读的错误描述，可直接展示给用户。
  final String message;

  NativeCaptureException(this.code, this.message);

  @override
  String toString() => 'NativeCaptureException($code): $message';
}

/// 一次录像落盘结果。
class RecordedVideo {
  /// 应用 Documents 目录下的 mp4 绝对路径。
  final String path;

  /// 录像时长（秒）。
  final double duration;

  const RecordedVideo({required this.path, required this.duration});

  factory RecordedVideo.fromMap(Map<dynamic, dynamic> map) {
    return RecordedVideo(
      path: (map['path'] as String? ?? '').trim(),
      duration: (map['duration'] as num? ?? 0).toDouble(),
    );
  }
}

/// 通道事件基类。
sealed class CaptureEvent {
  const CaptureEvent();
}

/// 语音识别 partial / final 文本。
class RecognitionEvent extends CaptureEvent {
  final String text;
  final bool isFinal;

  const RecognitionEvent({required this.text, required this.isFinal});
}

/// 录像状态变化。
class RecordingStateEvent extends CaptureEvent {
  /// recording / stopped / cancelled。
  final String status;
  final String? path;
  final double? duration;

  const RecordingStateEvent({
    required this.status,
    this.path,
    this.duration,
  });
}

/// 原生侧错误事件（code + message）。
class CaptureErrorEvent extends CaptureEvent {
  final String code;
  final String message;

  const CaptureErrorEvent({required this.code, required this.message});
}

/// 封装 iOS 原生通道：
/// - MethodChannel `selfie_prompt/capture`
/// - EventChannel `selfie_prompt/capture_events`
///
/// 所有失败都以 [NativeCaptureException] 抛出（含 code/message），
/// 不允许静默降级。
class NativeCaptureService {
  static const MethodChannel _methodChannel =
      MethodChannel('selfie_prompt/capture');
  static const EventChannel _eventChannel =
      EventChannel('selfie_prompt/capture_events');

  Stream<CaptureEvent>? _eventStream;

  /// 申请相机 / 麦克风 / 语音识别权限，返回各项是否授予。
  Future<Map<String, bool>> requestAuth() async {
    final raw = await _invokeMap('requestAuth');
    return raw.map((key, value) => MapEntry(key, value == true));
  }

  /// 开始录像（前置视频 + 麦克风音频，写 H.264/AAC mp4）。
  Future<void> startRecord() => _invokeVoid('startRecord');

  /// 停止录像，返回保存路径与时长（秒）。
  Future<RecordedVideo> stopRecord() async {
    final raw = await _invokeMap('stopRecord');
    return RecordedVideo.fromMap(raw);
  }

  /// 取消录像并删除未完成的文件。
  Future<void> cancelRecord() => _invokeVoid('cancelRecord');

  /// 开始流式语音识别（zh-CN，partial results，仅设备端）。
  Future<void> startRecognition() => _invokeVoid('startRecognition');

  /// 停止语音识别。
  Future<void> stopRecognition() => _invokeVoid('stopRecognition');

  /// 订阅原生事件流（识别文本 / 录像状态 / 错误）。
  Stream<CaptureEvent> events() {
    return _eventStream ??= _eventChannel
        .receiveBroadcastStream()
        .map(_decodeEvent)
        .asBroadcastStream();
  }

  Future<void> _invokeVoid(String method) async {
    await _invokeRaw(method);
  }

  Future<Map<dynamic, dynamic>> _invokeMap(String method) async {
    final result = await _invokeRaw(method);
    if (result is Map) return result;
    return <dynamic, dynamic>{};
  }

  Future<dynamic> _invokeRaw(String method) async {
    try {
      return await _methodChannel.invokeMethod(method);
    } on PlatformException catch (e) {
      throw NativeCaptureException(e.code, e.message ?? '未知错误');
    } on MissingPluginException {
      throw NativeCaptureException(
        'missing_plugin',
        '原生通道未注册：$method',
      );
    }
  }

  CaptureEvent _decodeEvent(dynamic raw) {
    if (raw is! Map) {
      return const CaptureErrorEvent(
        code: 'bad_event',
        message: '通道事件格式不正确',
      );
    }
    final map = Map<dynamic, dynamic>.from(raw);
    switch (map['type']) {
      case 'recognition':
        return RecognitionEvent(
          text: (map['text'] as String? ?? ''),
          isFinal: map['isFinal'] == true,
        );
      case 'recording':
        return RecordingStateEvent(
          status: (map['status'] as String? ?? 'unknown'),
          path: map['path'] as String?,
          duration: (map['duration'] as num?)?.toDouble(),
        );
      case 'error':
        return CaptureErrorEvent(
          code: (map['code'] as String? ?? 'unknown'),
          message: (map['message'] as String? ?? '未知错误'),
        );
      default:
        return CaptureErrorEvent(
          code: 'bad_event',
          message: '未知事件类型：${map['type']}',
        );
    }
  }
}
