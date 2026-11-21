import 'package:speech_to_text/speech_to_text.dart' as stt;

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

  /// 设备不具备识别能力 / 无中文语种。
  unavailable,

  /// 离线或识别会话出错，需降级。
  offline,
}

/// 语音识别服务（封装 speech_to_text）。
///
/// iOS 底层走 Apple Speech，Android 走系统 SpeechRecognizer；
/// 优先 on-device 识别，取 partial results，语种 zh-CN。
/// 任何一步不可用都返回对应状态，由上层切换到手动推进模式。
class SpeechService {
  final stt.SpeechToText _stt = stt.SpeechToText();

  bool _listening = false;
  bool get isListening => _listening;

  /// 初始化并校验权限、中文语种与识别能力。
  Future<SpeechStatus> init() async {
    bool available;
    try {
      available = await _stt.initialize(
        onStatus: _onStatus,
        onError: _onError,
      );
    } catch (_) {
      return SpeechStatus.unavailable;
    }
    if (!available) return SpeechStatus.unavailable;

    final permission = await _stt.hasPermission;
    if (!permission) return SpeechStatus.denied;

    final locales = await _stt.locales();
    final hasZh = locales.any((l) =>
        l.localeId.toLowerCase().replaceAll('_', '-').startsWith('zh'));
    if (!hasZh) return SpeechStatus.unavailable;

    return SpeechStatus.authorized;
  }

  /// 开始监听，持续回调识别文本（含 partial）。成功返回 true。
  Future<bool> startListening({
    required void Function(String words) onResult,
  }) async {
    if (!_stt.isAvailable) return false;
    try {
      await _stt.listen(
        onResult: (result) => onResult(result.recognizedWords),
        listenOptions: stt.SpeechListenOptions(
          partialResults: true,
          // 优先本地识别；平台不支持时由错误回调进入降级。
          onDevice: true,
          localeId: 'zh_CN',
          listenMode: stt.ListenMode.dictation,
          cancelOnError: true,
        ),
      );
      _listening = true;
      return true;
    } catch (_) {
      _listening = false;
      return false;
    }
  }

  /// 停止监听。
  Future<void> stop() async {
    _listening = false;
    await _stt.stop();
  }

  void _onStatus(String status) {
    _listening = status == 'listening';
  }

  void _onError(dynamic error) {
    _listening = false;
  }
}
