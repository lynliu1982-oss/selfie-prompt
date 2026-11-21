import 'package:flutter/widgets.dart';

import '../prompt/prompt_text_model.dart';
import '../scroll/prompt_scroll_controller.dart';
import '../speech/speech_service.dart';

/// 自拍提示词协调器：串联语音识别、对齐引擎、文本状态与滚动控制。
///
/// 降级策略：权限拒绝 / 无识别能力 / 离线或监听失败时，进入手动推进模式，
/// 右侧按钮变为「手动下一句」，功能仍可用。
///
/// 前后台切换：切后台 / 来电中断时暂停识别并保留已读进度，回前台自动续听。
class SelfiePromptController extends ChangeNotifier with WidgetsBindingObserver {
  final PromptTextModel model;
  final SpeechService speech;
  final PromptScrollController scroll;

  SpeechStatus status = SpeechStatus.unknown;
  bool _wasListening = false;

  SelfiePromptController({required String promptText})
      : model = PromptTextModel(promptText),
        speech = SpeechService(),
        scroll = PromptScrollController();

  /// 是否处于手动降级模式。
  bool get isFallback =>
      status == SpeechStatus.denied ||
      status == SpeechStatus.unavailable ||
      status == SpeechStatus.offline;

  /// 是否正在监听。
  bool get isListening => speech.isListening;

  /// 右侧主按钮文案。
  String get primaryButtonLabel =>
      isFallback ? '手动下一句' : (isListening ? '暂停' : '麦克风');

  /// 底部提示文案。
  String get hintText {
    switch (status) {
      case SpeechStatus.denied:
        return '语音权限被拒绝，可点击「手动下一句」逐句推进。';
      case SpeechStatus.unavailable:
        return '当前设备不支持语音识别，可点击「手动下一句」逐句推进。';
      case SpeechStatus.offline:
        return '语音识别暂不可用，可点击「手动下一句」逐句推进。';
      case SpeechStatus.listening:
        return '对着镜头朗读，文字会跟着你走';
      case SpeechStatus.authorized:
        return '语音就绪，请开始朗读。';
      case SpeechStatus.unknown:
        return '正在准备…';
    }
  }

  /// 初始化语音并开始监听；不可用时自动进入降级模式。
  Future<void> setup() async {
    WidgetsBinding.instance.addObserver(this);
    status = await speech.init();
    if (!isFallback) {
      await _startListening();
    }
    notifyListeners();
  }

  Future<void> _startListening() async {
    final ok = await speech.startListening(onResult: _onPartial);
    status = ok ? SpeechStatus.listening : SpeechStatus.offline;
    _wasListening = ok;
  }

  void _onPartial(String words) {
    model.updateFromSpeech(words);
    notifyListeners();
  }

  /// 右侧主按钮：语音模式下开始 / 暂停监听；降级模式下逐句推进。
  Future<void> primaryAction() async {
    if (isFallback) {
      model.advanceManually();
      notifyListeners();
      return;
    }
    if (speech.isListening) {
      await speech.stop();
      status = SpeechStatus.authorized;
    } else {
      await _startListening();
    }
    notifyListeners();
  }

  /// 重来：清空进度并回到顶部。
  void reset() {
    model.reset();
    scroll.jumpToTop();
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      // 中断：暂停识别，保留已读进度。
      _wasListening = speech.isListening;
      speech.stop();
    } else if (state == AppLifecycleState.resumed) {
      // 回前台：若之前在听且未降级，自动续听。
      if (_wasListening && !isFallback) {
        _startListening();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    speech.stop();
    scroll.dispose();
    super.dispose();
  }
}
