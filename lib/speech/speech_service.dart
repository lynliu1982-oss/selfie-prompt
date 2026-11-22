import 'dart:async';

import 'package:flutter/foundation.dart';

import '../capture/native_capture.dart';

/// 语音识别状态。
enum SpeechStatus {
  /// 尚未初始化。
  unknown,

  /// 权限与能力就绪，未开始监听。
  authorized,

  /// 正在监听。
  listening,

  /// 权限被拒绝。
  denied,

  /// 设备不具备识别能力 / 无可用语种。
  unavailable,

  /// 离线或识别会话出错，需降级。
  offline,
}

/// 语音识别服务（封装 iOS 原生 Apple SFSpeech 引擎）。
///
/// 识别音频由原生采集会话统一喂给 `SFSpeechAudioBufferRecognitionRequest`，
/// 取 partial results；识别语种跟随系统首选语言，由原生解析后回传，
/// Dart 不自行猜测语种；端侧不支持时回退系统默认（在线）。
/// 任何一步失败都会把 [NativeCaptureException]（code + message）落到
/// [lastError] 并触发 [onError]，不再静默吞掉。
class SpeechService {
  final NativeCaptureService _capture = NativeCaptureService();

  StreamSubscription<CaptureEvent>? _subscription;
  bool _listening = false;
  VoidCallback? _onSessionEnd;
  void Function(String words)? _onResult;

  /// 最近一次失败的错误（含 code / message / details），成功后清空。
  NativeCaptureException? lastError;

  /// 识别过程中收到原生错误时回调，供界面弹提示。
  VoidCallback? onError;

  /// 本次监听使用的语种与引擎类型（只来自原生回传）。
  RecognitionLocale? currentLocale;

  /// 语种信息变更回调（启动成功 / 切换时）。
  void Function(RecognitionLocale locale)? onLocaleChanged;

  bool get isListening => _listening;

  /// 初始化并校验权限与识别能力。
  Future<SpeechStatus> init() async {
    lastError = null;
    try {
      final auth = await _capture.requestAuth();
      final microphone = auth['microphone'] ?? false;
      final speech = auth['speech'] ?? false;

      if (!microphone) {
        lastError = NativeCaptureException(
          'permission_microphone_denied',
          '麦克风权限未授予，无法拾取朗读语音',
        );
        return SpeechStatus.denied;
      }
      if (!speech) {
        lastError = NativeCaptureException(
          'permission_speech_denied',
          '语音识别权限未授予，无法识别朗读内容',
        );
        return SpeechStatus.denied;
      }
      return SpeechStatus.authorized;
    } on NativeCaptureException catch (e) {
      lastError = e;
      return SpeechStatus.unavailable;
    }
  }

  /// 开始监听，持续回调识别文本（含 partial）。成功返回 true。
  ///
  /// [onSessionEnd] 在系统结束本次听写（静音超时 / final）时回调，供上层自动续听。
  /// 失败时抛出 [NativeCaptureException]，由上层弹提示，不返回 false 了事。
  Future<bool> startListening({
    required void Function(String words) onResult,
    VoidCallback? onSessionEnd,
  }) async {
    lastError = null;
    _onResult = onResult;
    _onSessionEnd = onSessionEnd;

    final info = await _capture.startRecognition();
    currentLocale = info;
    onLocaleChanged?.call(info);
    _subscription ??= _capture.events().listen(_onEvent);
    _listening = true;
    return true;
  }

  /// 停止监听（主动停止不会触发 [onSessionEnd]）。
  Future<void> stop() async {
    _listening = false;
    _onSessionEnd = null;
    try {
      await _capture.stopRecognition();
    } catch (_) {
      // 停止阶段的二次失败不向上抛，避免影响页面退出流程。
    }
  }

  /// 释放事件订阅。
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }

  void _onEvent(CaptureEvent event) {
    switch (event) {
      case RecognitionEvent(:final text, :final isFinal):
        if (text.trim().isNotEmpty) _onResult?.call(text);
        if (isFinal) {
          _listening = false;
          final callback = _onSessionEnd;
          _onSessionEnd = null;
          callback?.call();
        }
      case RecognitionInfoEvent(:final locale):
        currentLocale = locale;
        onLocaleChanged?.call(locale);
      case CaptureErrorEvent(:final code, :final message, :final details):
        _listening = false;
        lastError = NativeCaptureException(code, message, details);
        onError?.call();
      case RecordingStateEvent():
        // 录像状态由协调器另行订阅，这里忽略。
        break;
      case AudioLevelEvent():
        // 电平表由协调器直接订阅刷新，这里忽略。
        break;
      case RecognitionDiagEvent():
        // 诊断事件由协调器落 diag.log，这里忽略。
        break;
    }
  }
}
