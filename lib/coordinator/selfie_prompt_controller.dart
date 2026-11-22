import 'dart:async';

import 'package:flutter/widgets.dart';

import '../capture/native_capture.dart';
import '../prompt/prompt_text_model.dart';
import '../scroll/prompt_scroll_controller.dart';
import '../speech/speech_service.dart';

/// 自拍提示词协调器：串联语音识别、录像采集、对齐引擎、文本状态与滚动控制。
///
/// 可见性约定：
/// - 权限拒绝 / 无识别能力 / 会话出错：进入手动推进模式，同时把具体错误
///   （code + message）落到 [lastError]，由界面弹提示，不静默改文案；
/// - 系统听写静音超时结束：自动续听（连续失败仍记 [_restartFailures]，
///   但每次失败都带错误信息上抛）；
/// - 超过 8 秒没听到内容：提示「没听到声音」，但不打断；
/// - 读完最后一句：停止监听，进入完成态；
/// - 切后台：暂停识别并保留进度，回前台自动续听。
class SelfiePromptController extends ChangeNotifier with WidgetsBindingObserver {
  final PromptTextModel model;
  final SpeechService speech;
  final PromptScrollController scroll;
  final NativeCaptureService capture = NativeCaptureService();
  final bool autoScroll;

  SpeechStatus status = SpeechStatus.unknown;
  bool _wantListening = false;
  bool _wasListeningBeforePause = false;
  int _restartFailures = 0;
  DateTime? _lastSpeechAt;
  Timer? _watchdog;
  Timer? _recordTimer;
  StreamSubscription<CaptureEvent>? _captureSub;
  bool _completed = false;

  /// 当前是否正在录像。
  bool isRecording = false;

  /// 最近一次落盘视频的路径与时长（秒）。
  String? recordedPath;
  double? recordedDuration;
  DateTime? _recordStartAt;

  /// 最近一次失败的错误（含 code / message），供界面弹提示。
  NativeCaptureException? lastError;

  SelfiePromptController({
    required String promptText,
    this.autoScroll = true,
  })  : model = PromptTextModel(promptText),
        speech = SpeechService(),
        scroll = PromptScrollController();

  /// 是否处于手动降级模式。
  bool get isFallback =>
      status == SpeechStatus.denied ||
      status == SpeechStatus.unavailable ||
      status == SpeechStatus.offline;

  /// 是否正在监听。
  bool get isListening => speech.isListening;

  /// 是否已读完。
  bool get isCompleted => _completed;

  /// 是否长时间没有听到内容。
  bool get isSilent {
    final last = _lastSpeechAt;
    if (last == null) return false;
    return DateTime.now().difference(last).inSeconds >= 8;
  }

  /// 录像已进行时长（秒）。
  Duration get recordElapsed => _recordStartAt == null
      ? Duration.zero
      : DateTime.now().difference(_recordStartAt!);

  /// 右侧主按钮文案。
  String get primaryButtonLabel {
    if (_completed) return '再读一遍';
    if (isFallback) return '手动下一句';
    return isListening ? '暂停' : '继续';
  }

  /// 底部提示文案。
  String get hintText {
    if (_completed) return '已经读完，可点「再读一遍」重新开始。';
    switch (status) {
      case SpeechStatus.denied:
        return '语音识别权限未开启，可点「手动下一句」逐句推进。';
      case SpeechStatus.unavailable:
        return '当前设备不支持语音识别，可点「手动下一句」逐句推进。';
      case SpeechStatus.offline:
        return '语音识别暂不可用，可点「手动下一句」逐句推进。';
      case SpeechStatus.listening:
        return isSilent ? '没听到声音，靠近点麦克风或手动点下一句' : '对着镜头朗读，文字会跟着你走';
      case SpeechStatus.authorized:
        return '语音就绪，点麦克风开始朗读。';
      case SpeechStatus.unknown:
        return '正在准备…';
    }
  }

  /// 初始化语音并开始监听；不可用时自动进入降级模式，错误写入 [lastError]。
  Future<void> setup() async {
    WidgetsBinding.instance.addObserver(this);
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (speech.isListening || isRecording) notifyListeners();
    });
    _captureSub = capture.events().listen(_onCaptureEvent);
    speech.onError = _handleSpeechError;

    status = await speech.init();
    if (speech.lastError != null) lastError = speech.lastError;

    if (!isFallback) {
      try {
        await _startListening();
      } on NativeCaptureException {
        // 错误已写入 lastError 并 notifyListeners，由界面弹提示，不再向上抛。
      }
    }
    notifyListeners();
  }

  Future<void> _startListening() async {
    _wantListening = true;
    try {
      await speech.startListening(
        onResult: _onPartial,
        onSessionEnd: _onSessionEnd,
      );
      _restartFailures = 0;
      _lastSpeechAt = DateTime.now();
      status = SpeechStatus.listening;
    } on NativeCaptureException catch (e) {
      lastError = e;
      _restartFailures++;
      if (_restartFailures >= 3) {
        _wantListening = false;
        status = SpeechStatus.offline;
      }
      notifyListeners();
      rethrow;
    }
    notifyListeners();
  }

  void _handleSpeechError() {
    final err = speech.lastError;
    lastError = err;
    if (err != null) {
      debugPrint('[Prompt] speech error ${err.code}: ${err.message}');
    }
    notifyListeners();
  }

  /// 系统听写静音超时结束 → 自动续听。
  void _onSessionEnd() {
    if (!_wantListening || isFallback || _completed) return;
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      if (_wantListening && !_completed) _startListening();
    });
  }

  void _onPartial(String words) {
    if (words.trim().isNotEmpty) {
      _lastSpeechAt = DateTime.now();
      _restartFailures = 0;
    }
    model.updateFromSpeech(words);
    if (model.progress >= 0.999 && !_completed) _finish();
    notifyListeners();
  }

  void _finish() {
    _completed = true;
    _wantListening = false;
    speech.stop();
    status = SpeechStatus.authorized;
  }

  /// 右侧主按钮：语音模式下开始 / 暂停；降级模式逐句推进；完成后重新开始。
  Future<void> primaryAction() async {
    if (_completed) {
      await reset();
      return;
    }
    if (isFallback) {
      model.advanceManually();
      if (model.progress >= 0.999) _finish();
      notifyListeners();
      return;
    }
    if (speech.isListening) {
      _wantListening = false;
      await speech.stop();
      status = SpeechStatus.authorized;
    } else {
      await _startListening();
    }
    notifyListeners();
  }

  /// 开始录像（前置视频 + 麦克风音频）。失败抛出 [NativeCaptureException]。
  Future<void> startRecording() async {
    lastError = null;
    try {
      await capture.startRecord();
      isRecording = true;
      recordedPath = null;
      recordedDuration = null;
      _recordStartAt = DateTime.now();
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        notifyListeners();
      });
      notifyListeners();
    } on NativeCaptureException catch (e) {
      lastError = e;
      notifyListeners();
      rethrow;
    }
  }

  /// 停止录像，返回落盘结果；失败抛出 [NativeCaptureException]。
  Future<RecordedVideo?> stopRecording() async {
    if (!isRecording) return null;
    try {
      final video = await capture.stopRecord();
      isRecording = false;
      _recordTimer?.cancel();
      _recordStartAt = null;
      recordedPath = video.path;
      recordedDuration = video.duration;
      notifyListeners();
      return video;
    } on NativeCaptureException catch (e) {
      lastError = e;
      notifyListeners();
      rethrow;
    }
  }

  /// 取消录像并删除未完成文件。
  Future<void> cancelRecording() async {
    try {
      await capture.cancelRecord();
    } on NativeCaptureException catch (e) {
      lastError = e;
      notifyListeners();
      rethrow;
    }
  }

  /// 重来：清空进度、回到顶部并恢复监听。
  Future<void> reset() async {
    _completed = false;
    model.reset();
    scroll.jumpToTop();
    notifyListeners();
    if (!isFallback) {
      try {
        await _startListening();
      } on NativeCaptureException {
        // 同上：错误走 lastError 与界面提示。
      }
    }
    notifyListeners();
  }

  /// 切换自动滚动开关（设置页即时生效）。
  bool get autoScrollEnabled => autoScroll;

  void _onCaptureEvent(CaptureEvent event) {
    switch (event) {
      case RecordingStateEvent(:final status, :final path, :final duration):
        if (status == 'stopped') {
          isRecording = false;
          _recordTimer?.cancel();
          _recordStartAt = null;
          if (path != null && path.isNotEmpty) {
            recordedPath = path;
            recordedDuration = duration;
          }
        } else if (status == 'cancelled') {
          isRecording = false;
          _recordTimer?.cancel();
          _recordStartAt = null;
        }
        notifyListeners();
      case CaptureErrorEvent(:final code, :final message):
        lastError = NativeCaptureException(code, message);
        debugPrint('[Prompt] capture error $code: $message');
        notifyListeners();
      case RecognitionEvent():
        break;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _wasListeningBeforePause = speech.isListening;
      _wantListening = false;
      speech.stop();
    } else if (state == AppLifecycleState.resumed) {
      if (_wasListeningBeforePause && !isFallback && !_completed) {
        _startListening();
      }
    }
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _recordTimer?.cancel();
    _captureSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    speech.stop();
    speech.dispose();
    scroll.dispose();
    super.dispose();
  }
}
