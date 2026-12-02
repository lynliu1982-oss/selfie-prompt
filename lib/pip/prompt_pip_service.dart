import 'dart:async';

import 'package:flutter/services.dart';

import '../capture/native_capture.dart';

/// 悬浮提词画中画服务：MethodChannel `selfie_prompt/pip`。
///
/// 原生把提示词渲染成视频帧喂给系统画中画，小窗可浮在抖音 / 视频号等
/// 其他 App 之上；画中画自带的播放 / 暂停控制滚动，关闭小窗即停止。
class PromptPipService {
  static const MethodChannel _channel = MethodChannel('selfie_prompt/pip');
  static const Duration _timeout = Duration(seconds: 5);

  /// 原生推回的状态变化：started / stopped / error:<message>。
  final StreamController<String> _stateController =
      StreamController<String>.broadcast();

  Stream<String> get stateChanges => _stateController.stream;

  PromptPipService() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onPipStarted':
          _stateController.add('started');
        case 'onPipStopped':
          _stateController.add('stopped');
        case 'onPipError':
          final message =
              (call.arguments as Map?)?['message'] as String? ?? '画中画启动失败';
          _stateController.add('error:$message');
      }
    });
  }

  /// 开启悬浮画中画：[text] 为整篇提示词，[fontSize] 为画中画内字号，
  /// [speed] 为滚动速度（点 / 秒）。悬浮只是把提示板浮起来，
  /// 不启动录音 / 录像。
  Future<void> startPip({
    required String text,
    required double fontSize,
    required double speed,
  }) async {
    await _invokeVoid('startPip', {
      'text': text,
      'fontSize': fontSize,
      'speed': speed,
    });
  }

  /// 关闭悬浮画中画。
  Future<void> stopPip() => _invokeVoid('stopPip');

  /// 当前画中画是否在浮着。
  Future<bool> isPipActive() async {
    final result = await _invokeRaw('isPipActive');
    return result == true;
  }

  void dispose() => _stateController.close();

  Future<void> _invokeVoid(String method, [Object? arguments]) async {
    await _invokeRaw(method, arguments);
  }

  Future<dynamic> _invokeRaw(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod(method, arguments).timeout(
            _timeout,
            onTimeout: () => throw TimeoutException('pip channel timeout'),
          );
    } on PlatformException catch (e) {
      throw NativeCaptureException(e.code, e.message ?? '画中画操作失败');
    } on MissingPluginException {
      throw NativeCaptureException('missing_plugin', '原生通道未注册：$method');
    } on TimeoutException {
      throw NativeCaptureException('channel_timeout', '画中画调用超时：$method');
    } catch (e) {
      throw NativeCaptureException('channel_error', '画中画调用异常：$method');
    }
  }
}
