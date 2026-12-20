import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

import '../capture/native_capture.dart';
import '../diag/diag_log.dart';
import '../i18n/app_strings.dart';
import '../prompt/prompt_text_model.dart';
import '../scroll/prompt_scroll_controller.dart';
import '../speech/speech_service.dart';
import 'silence_policy.dart';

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
  Timer? _audioTimer;
  Timer? _audioStartWatchdog;
  Timer? _silentTimer;
  StreamSubscription<CaptureEvent>? _captureSub;
  bool _completed = false;
  bool _disposed = false;

  /// 当前是否正在录像（原生已真正开录）。
  bool isRecording = false;

  /// 录像是否已暂停（分段录：暂停结束当前段，继续新起一段）。
  bool isPaused = false;

  /// 录像已累计的暂停时长（计时冻结用）。
  Duration _pausedTotal = Duration.zero;

  /// 本次暂停的开始时刻；未暂停时为 null。
  DateTime? _pauseStartedAt;

  /// 点击后、原生确认开录前的启动中态；按钮 / 横幅立即进入该态，不等通道回调。
  bool isStarting = false;

  /// 启动看门狗：5 秒内没真正起录就报可见错误。
  Timer? _recordStartWatchdog;

  /// 界面是否处于「启动中或已在录」。
  bool get recordingActive => isStarting || isRecording;

  /// 最近一次落盘视频的路径与时长（秒）。
  String? recordedPath;
  double? recordedDuration;
  int? recordedSizeBytes;
  bool albumSaved = false;
  String? albumAssetId;
  String? albumErrorCode;
  String? albumErrorMessage;
  DateTime? _recordStartAt;

  /// 当前是否正在录音（原生已真正开录，纯音频 .m4a）。
  bool isAudioRecording = false;

  /// 录音是否已暂停（分段录）。
  bool isAudioPaused = false;

  /// 录音已累计的暂停时长（计时冻结用）。
  Duration _audioPausedTotal = Duration.zero;

  /// 本次录音暂停的开始时刻；未暂停时为 null。
  DateTime? _audioPauseStartedAt;

  /// 点击录音后、原生确认开录前的启动中态。
  bool isAudioStarting = false;

  /// 当前是否在录音页：页面切换态，与是否正在录音无关。
  /// 录音页与录像页是两个页面：切页不自动开录，点页内录制按钮才开始录。
  bool audioMode = false;

  /// 进入录音页（只切页，不开录）。
  void enterAudioMode() {
    audioMode = true;
    notifyListeners();
  }

  /// 回到录像页（只切页；录制中不切，由调用方先拦）。
  void exitAudioMode() {
    audioMode = false;
    notifyListeners();
  }

  /// 界面是否处于录音页（在录音页、启动中或已在录音都算）。
  bool get audioActive => audioMode || isAudioStarting || isAudioRecording;

  /// 最近一次落盘音频的路径与时长（秒）。
  String? recordedAudioPath;
  double? recordedAudioDuration;
  int? recordedAudioSizeBytes;
  DateTime? _audioStartAt;

  /// 录音已进行时长（秒），暂停期间冻结（不计暂停时间）。
  Duration get audioRecordElapsed {
    final start = _audioStartAt;
    if (start == null) return Duration.zero;
    var elapsed = DateTime.now().difference(start) - _audioPausedTotal;
    final pauseStarted = _audioPauseStartedAt;
    if (pauseStarted != null) {
      elapsed -= DateTime.now().difference(pauseStarted);
    }
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  /// 当前是否为后置镜头。
  bool isRearCamera = false;

  /// 最近一次失败的错误（含 code / message / details），供界面弹提示。
  NativeCaptureException? lastError;

  /// 识别启动后 20 秒仍无任何 partial，提示未识别到内容。
  bool silentTooLong = false;

  /// 识别 tap 同一缓冲区回推的实时电平（0~1），仅用于右上角分段电平条。
  double micLevel = 0;
  final Stopwatch _readingClock = Stopwatch()..start();

  /// 本次识别使用的语种与引擎类型（只来自原生回传，Dart 不猜语种）。
  RecognitionLocale? recognitionLocale;

  /// 界面语言设置码（'system' 为跟随系统），由页面在设置变化时同步；
  /// 只用于界面文案，识别语种走 [_recognitionLocaleOverride]。
  String _languageSetting = 'system';

  /// 传给原生的识别语种覆盖（BCP-47）；null 为跟随系统。
  String? _recognitionLocaleOverride;

  /// 语种解析失败的错误码；成功 / 解析中为 null。
  String? localeErrorCode;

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
    return DateTime.now().difference(last).inSeconds >= SilencePolicy.silentHintSeconds;
  }

  /// 录像已进行时长（秒），暂停期间冻结（不计暂停时间）。
  Duration get recordElapsed {
    final start = _recordStartAt;
    if (start == null) return Duration.zero;
    var elapsed = DateTime.now().difference(start) - _pausedTotal;
    final pauseStarted = _pauseStartedAt;
    if (pauseStarted != null) {
      elapsed -= DateTime.now().difference(pauseStarted);
    }
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  /// 识别语种展示文案（原生回传的 displayName，如「中文（设备端）」）；未解析到时为 null。
  String? get localeLabel => recognitionLocale?.displayName;

  /// 降级 / 完成模式左侧小按钮文案（跟界面语言）。
  String get primaryButtonLabel {
    final lang = AppStrings.resolve(_languageSetting);
    if (_completed) return AppStrings.text(lang, 'readAgain');
    return AppStrings.text(lang, 'manualNext');
  }

  /// 底部提示文案（跟界面语言）。
  String get hintText {
    final lang = AppStrings.resolve(_languageSetting);
    if (_completed) return AppStrings.text(lang, 'hintCompleted');
    switch (status) {
      case SpeechStatus.denied:
        return AppStrings.text(lang, 'hintDenied');
      case SpeechStatus.unavailable:
        return AppStrings.text(lang, 'hintUnavailable');
      case SpeechStatus.offline:
        return AppStrings.text(lang, 'hintOffline');
      case SpeechStatus.listening:
        if (silentTooLong) {
          return AppStrings.text(lang, 'hintSilentTooLong');
        }
        return isSilent
            ? AppStrings.text(lang, 'hintSilent')
            : AppStrings.text(lang, 'hintListening');
      case SpeechStatus.authorized:
        return AppStrings.text(lang, 'hintAuthorized');
      case SpeechStatus.unknown:
        return AppStrings.text(lang, 'hintUnknown');
    }
  }

  /// 初始化语音并开始监听；不可用时自动进入降级模式，错误写入 [lastError]。
  Future<void> setup() async {
    DiagLog.instance.log('runner_setup_start');
    WidgetsBinding.instance.addObserver(this);
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (speech.isListening || isRecording) notifyListeners();
    });
    _captureSub = capture.events().listen(_onCaptureEvent);
    speech.onError = _handleSpeechError;
    speech.onLocaleChanged = _handleLocale;

    // 首帧只渲染骨架；语种解析与识别启动都放到首帧之后，避免阻塞进页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      unawaited(_resolveLocale());
    });

    status = await speech.init();
    if (speech.lastError != null) lastError = speech.lastError;

    // 进页即起监听，提词页停留时量表一直有数据；录像开始只兜底确保在跑、不重复起。
    if (!isFallback) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (_disposed) return;
        try {
          await _startListening();
        } on NativeCaptureException catch (e) {
          DiagLog.instance.log('recognition_start_failed', {'code': e.code});
        }
      });
    } else {
      DiagLog.instance.log('runner_setup_fallback', {'status': status.name});
    }
    notifyListeners();
  }

  bool _inPlayback = false;
  Future<void> suspendForPlayback() async {
    _inPlayback = true;
    _wantListening = false;
    _speechGeneration++;
    _cancelSilentTimer();
    try {
      await speech.stop();
    } catch (error) {
      debugPrint('Stop recognition: $error');
    }
  }

  Future<void> resumeAfterPlayback() async {
    _inPlayback = false;
    if (!_disposed && model.fullText.isNotEmpty) await ensureListeningForRecording();
  }

  bool _startingSpeech = false;

  /// 听写会话代次：每次新起监听 +1；重来时 +1 作废旧会话。
  /// 旧会话的识别结果是累计文本，带着重来之前念过的内容，
  /// 必须丢掉，否则刚清掉的已读进度会被它瞬间刷回来。
  int _speechGeneration = 0;

  Future<void> _startListening() async {
    if (_inPlayback || model.fullText.isEmpty || _startingSpeech || speech.isListening) return;
    _startingSpeech = true;
    if (!speech.isListening) model.beginSpeechSession();
    _wantListening = true;
    // 新会话取新代次；旧会话迟到的识别结果直接丢掉。
    final generation = ++_speechGeneration;
    try {
      await speech.startListening(
        onResult: (words) {
          if (generation == _speechGeneration) _onPartial(words);
        },
        onSessionEnd: _onSessionEnd,
      );
      _restartFailures = 0;
      _lastSpeechAt = DateTime.now();
      status = SpeechStatus.listening;
      _armSilentTimer();
    } on NativeCaptureException catch (e) {
      lastError = e;
      _restartFailures++;
      DiagLog.instance.log('recognition_start_failed', {'code': e.code});
      if (_restartFailures >= 3) {
        _wantListening = false;
        status = SpeechStatus.offline;
      }
      notifyListeners();
      rethrow;
    } finally {
      _startingSpeech = false;
    }
    notifyListeners();
  }

  void _handleLocale(RecognitionLocale locale) {
    recognitionLocale = locale;
    localeErrorCode = null;
    DiagLog.instance.log('locale_resolved', {
      'locale': locale.locale,
      'onDevice': locale.onDevice,
      'matchStrategy': 'preferredLanguages',
    });
    notifyListeners();
  }

  /// 进页预解析一次语种（不启动识别任务）；成功 / 失败都落 diag 并刷新 chip。
  Future<void> _resolveLocale() async {
    try {
      final info = await capture.getRecognitionLocale();
      recognitionLocale = info;
      localeErrorCode = null;
      DiagLog.instance.log('locale_resolved', {
        'locale': info.locale,
        'onDevice': info.onDevice,
        'matchStrategy': 'preferredLanguages',
      });
    } catch (e) {
      final err = e is NativeCaptureException ? e : _wrapCaptureError(e);
      localeErrorCode = err.code;
      DiagLog.instance.log('locale_resolve_failed', {
        'code': err.code,
        'candidates': err.details,
      });
    }
    notifyListeners();
  }

  void _handleSpeechError() {
    final err = speech.lastError;
    lastError = err;
    if (err != null) {
      debugPrint('[Prompt] speech error ${err.code}: ${err.message}');
      DiagLog.instance.log('recognition_failed', {'code': err.code});
      if (err.code == 'locale_ondevice_unsupported') {
        localeErrorCode = err.code;
      }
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

  void _armSilentTimer() {
    _silentTimer?.cancel();
    silentTooLong = false;
    _silentTimer = Timer(Duration(seconds: SilencePolicy.silentTooLongSeconds), () {
      if (_disposed || !speech.isListening || _completed) return;
      silentTooLong = true;
      DiagLog.instance.log('recognition_silent_20s', {
        'seconds': SilencePolicy.silentTooLongSeconds,
        'listening': speech.isListening,
      });
      notifyListeners();
    });
  }

  void _cancelSilentTimer() {
    _silentTimer?.cancel();
    _silentTimer = null;
  }

  void _onPartial(String words) {
    if (words.trim().isNotEmpty) {
      _lastSpeechAt = DateTime.now();
      _restartFailures = 0;
      silentTooLong = false;
      _cancelSilentTimer();
    }
    model.updateFromSpeech(
      words,
      cumulative: true,
      nowMs: _readingClock.elapsedMilliseconds,
    );
    if (model.progress >= 0.999 && !_completed) _finish();
    notifyListeners();
  }

  /// 网页预览模拟朗读进度（已「念」到的字符数），仅 kIsWeb 使用。
  double _webSimSpoken = 0;

  /// 网页预览没有真识别：录像时按正常语速把提示词逐字喂给对齐引擎，
  /// 让预览能演示提词跟随与平滑滚动。iOS 不走这里。
  void _webSimulateReading() {
    if (!kIsWeb || !isRecording || isPaused || _completed) return;
    final text = model.fullText;
    if (_webSimSpoken >= text.length) return;
    final latin = RegExp(r'[A-Za-z]').allMatches(text).length;
    // 英文约 13 字符/秒，中文约 5 字/秒；计时器 100ms 一跳。
    _webSimSpoken += (latin * 2 > text.length ? 1.3 : 0.5);
    final end = _webSimSpoken.ceil().clamp(0, text.length);
    _onPartial(text.substring(0, end));
  }

  void _finish() {
    _completed = true;
    _wantListening = false;
    speech.stop();
    status = SpeechStatus.authorized;
  }

  /// 左侧小按钮：完成后重新开始；降级模式逐句推进。语音监听随录像联动，不走此按钮。
  Future<void> primaryAction() async {
    if (_completed) {
      await reset();
      return;
    }
    if (isFallback) {
      model.advanceManually();
      if (model.progress >= 0.999) _finish();
      notifyListeners();
    }
  }

  /// 录像开始后确保监听在跑：已在监听或降级 / 完成态不重复起，避免第二套机制。
  Future<void> ensureListeningForRecording() async {
    if (isFallback || _completed || speech.isListening) return;
    try {
      await _startListening();
    } on NativeCaptureException catch (e) {
      DiagLog.instance.log('recognition_start_failed', {'code': e.code});
    }
  }

  /// 同步界面语言设置：界面文案走该设置；识别语种同步给原生，
  /// 正在监听时重启识别任务让新语种生效（朗读进度不重置）。
  Future<void> setRecognitionLanguage(String code) async {
    _languageSetting = code;
    final bcp47 = AppStrings.recognitionLocale(code);
    if (bcp47 == _recognitionLocaleOverride) {
      notifyListeners();
      return;
    }
    _recognitionLocaleOverride = bcp47;
    try {
      await capture.setRecognitionLocale(bcp47);
    } on NativeCaptureException catch (e) {
      lastError = e;
      DiagLog.instance.log('recognition_locale_failed', {'code': e.code});
      notifyListeners();
      return;
    }
    DiagLog.instance.log('recognition_locale_set', {
      'setting': code,
      'locale': bcp47 ?? 'system',
    });
    if (speech.isListening && !_completed && !isFallback) {
      _wantListening = true;
      await speech.stop();
      try {
        await _startListening();
      } on NativeCaptureException catch (e) {
        DiagLog.instance.log('recognition_start_failed', {'code': e.code});
      }
    }
    notifyListeners();
  }

  /// 清掉暂停态（停止 / 重来 / 取消 / 新开录时调用）。
  void _resetPauseState() {
    isPaused = false;
    _pausedTotal = Duration.zero;
    _pauseStartedAt = null;
    isAudioPaused = false;
    _audioPausedTotal = Duration.zero;
    _audioPauseStartedAt = null;
  }

  /// 暂停录像：原生结束当前分段，计时冻结；继续时新起一段。
  Future<void> pauseRecording() async {
    if (!isRecording || isPaused) return;
    try {
      await capture.pauseRecord();
    } catch (e) {
      lastError = _wrapCaptureError(e);
      notifyListeners();
      rethrow;
    }
    isPaused = true;
    _pauseStartedAt = DateTime.now();
    DiagLog.instance.log('record_paused');
    notifyListeners();
  }

  /// 继续录像：原生新起一段。
  Future<void> resumeRecording() async {
    if (!isRecording || !isPaused) return;
    try {
      await capture.resumeRecord();
    } catch (e) {
      lastError = _wrapCaptureError(e);
      notifyListeners();
      rethrow;
    }
    if (_pauseStartedAt != null) {
      _pausedTotal += DateTime.now().difference(_pauseStartedAt!);
      _pauseStartedAt = null;
    }
    isPaused = false;
    DiagLog.instance.log('record_resumed');
    notifyListeners();
  }

  /// 暂停录音（分段录，计时冻结）。
  Future<void> pauseAudioRecording() async {
    if (!isAudioRecording || isAudioPaused) return;
    try {
      await capture.pauseAudioRecord();
    } catch (e) {
      lastError = _wrapCaptureError(e);
      notifyListeners();
      rethrow;
    }
    isAudioPaused = true;
    _audioPauseStartedAt = DateTime.now();
    DiagLog.instance.log('audio_record_paused');
    notifyListeners();
  }

  /// 继续录音：新起一段。
  Future<void> resumeAudioRecording() async {
    if (!isAudioRecording || !isAudioPaused) return;
    try {
      await capture.resumeAudioRecord();
    } catch (e) {
      lastError = _wrapCaptureError(e);
      notifyListeners();
      rethrow;
    }
    if (_audioPauseStartedAt != null) {
      _audioPausedTotal +=
          DateTime.now().difference(_audioPauseStartedAt!);
      _audioPauseStartedAt = null;
    }
    isAudioPaused = false;
    DiagLog.instance.log('audio_record_resumed');
    notifyListeners();
  }

  /// 开始录像（前置视频 + 麦克风音频）。失败抛出 [NativeCaptureException]。
  /// 按下瞬间先进入启动中态，不等原生回调；5 秒内没起录报可见错误。
  Future<void> startRecording() async {
    lastError = null;
    _resetPauseState();
    recordedPath = null;
    recordedDuration = null;
    recordedSizeBytes = null;
    albumSaved = false;
    albumAssetId = null;
    albumErrorCode = null;
    albumErrorMessage = null;
    isStarting = true;
    isRecording = false;
    notifyListeners();

    _recordStartWatchdog?.cancel();
    _recordStartWatchdog = Timer(const Duration(seconds: 5), () {
      if (_disposed || isRecording) return;
      isStarting = false;
      lastError = NativeCaptureException(
        'record_start_timeout',
        AppStrings.text(AppStrings.resolve(_languageSetting), 'recordStartTimeout'),
      );
      DiagLog.instance.log('record_start_failed', {'code': 'record_start_timeout'});
      notifyListeners();
    });

    try {
      await capture.prepareExposure();
      if (_disposed || !isStarting) return;
      await capture.startRecord();
      if (_disposed) return;
      _recordStartWatchdog?.cancel();
      isStarting = false;
      isRecording = true;
      _recordStartAt = DateTime.now();
      _recordTimer?.cancel();
      // 计时器 100ms 刷新，保证按钮计时走格。
      _recordTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
        _webSimulateReading();
        notifyListeners();
      });
      DiagLog.instance.log('record_start');
      unawaited(ensureListeningForRecording());
      notifyListeners();
    } catch (e) {
      _recordStartWatchdog?.cancel();
      isStarting = false;
      isRecording = false;
      _recordStartAt = null;
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('record_start_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 停止录像，返回落盘结果；失败抛出 [NativeCaptureException]。
  Future<RecordedVideo?> stopRecording() async {
    if (!recordingActive) return null;
    _recordStartWatchdog?.cancel();
    if (!isRecording) {
      // 启动中就被点停：复位态，不向原生发停止。
      isStarting = false;
      notifyListeners();
      return null;
    }
    try {
      final video = await capture.stopRecord();
      isRecording = false;
      _recordTimer?.cancel();
      _recordStartAt = null;
      _resetPauseState();
      recordedPath = video.path;
      recordedDuration = video.duration;
      recordedSizeBytes = video.fileSizeBytes;
      albumSaved = video.albumSaved;
      albumAssetId = video.albumAssetId;
      albumErrorCode = video.albumErrorCode;
      albumErrorMessage = video.albumErrorMessage;
      // 录像结束不停识别监听，提词页停留期间量表持续有数据。
      DiagLog.instance.log('record_stop', {
        'fileName': video.path.split('/').last,
        'duration': video.duration.toStringAsFixed(2),
        'sizeBytes': video.fileSizeBytes,
        'albumSaved': video.albumSaved,
        'albumAssetId': video.albumAssetId,
        'albumErrorCode': video.albumErrorCode,
        'albumErrorMessage': video.albumErrorMessage,
      });
      notifyListeners();
      return video;
    } catch (e) {
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('record_stop_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 把已落盘的视频写入系统相册（用户在停止后点“保存”时才调），
  /// 回传是否成功与资产标识；失败抛出 [NativeCaptureException]。
  Future<AlbumResult> saveVideoToAlbum(String path) async {
    try {
      final album = await capture.saveVideoToPhotos(path);
      albumSaved = album.saved;
      albumAssetId = album.assetId;
      albumErrorCode = album.errorCode;
      albumErrorMessage = album.errorMessage;
      DiagLog.instance.log('video_saved_to_album', {
        'saved': album.saved,
        'assetId': album.assetId,
        'errorCode': album.errorCode,
      });
      notifyListeners();
      return album;
    } catch (e) {
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('video_save_to_album_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 开始录音（只录麦克风，落盘 .m4a；录音时界面切全屏提示词）。
  /// 按下瞬间先进入启动中态，不等原生回调；5 秒内没起录报可见错误。
  Future<void> startAudioRecording() async {
    lastError = null;
    _resetPauseState();
    recordedAudioPath = null;
    recordedAudioDuration = null;
    recordedAudioSizeBytes = null;
    isAudioStarting = true;
    isAudioRecording = false;
    notifyListeners();

    _audioStartWatchdog?.cancel();
    _audioStartWatchdog = Timer(const Duration(seconds: 5), () {
      if (_disposed || isAudioRecording) return;
      isAudioStarting = false;
      lastError = NativeCaptureException(
        'audio_record_start_timeout',
        AppStrings.text(AppStrings.resolve(_languageSetting), 'audioRecordStartTimeout'),
      );
      DiagLog.instance.log('audio_record_start_failed', {'code': 'audio_record_start_timeout'});
      notifyListeners();
    });

    try {
      await capture.startAudioRecord();
      if (_disposed) return;
      _audioStartWatchdog?.cancel();
      isAudioStarting = false;
      isAudioRecording = true;
      _audioStartAt = DateTime.now();
      _audioTimer?.cancel();
      _audioTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
        notifyListeners();
      });
      DiagLog.instance.log('audio_record_start');
      unawaited(ensureListeningForRecording());
      notifyListeners();
    } catch (e) {
      _audioStartWatchdog?.cancel();
      isAudioStarting = false;
      isAudioRecording = false;
      _audioStartAt = null;
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('audio_record_start_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 停止录音，返回落盘结果；失败抛出 [NativeCaptureException]。
  Future<RecordedAudio?> stopAudioRecording() async {
    if (!isAudioStarting && !isAudioRecording) return null;
    _audioStartWatchdog?.cancel();
    if (!isAudioRecording) {
      // 启动中就被点停：复位态，不向原生发停止。
      isAudioStarting = false;
      notifyListeners();
      return null;
    }
    try {
      final audio = await capture.stopAudioRecord();
      isAudioRecording = false;
      _audioTimer?.cancel();
      _audioStartAt = null;
      _resetPauseState();
      recordedAudioPath = audio.path;
      recordedAudioDuration = audio.duration;
      recordedAudioSizeBytes = audio.fileSizeBytes;
      DiagLog.instance.log('audio_record_stop', {
        'fileName': audio.path.split('/').last,
        'duration': audio.duration.toStringAsFixed(2),
        'sizeBytes': audio.fileSizeBytes,
      });
      notifyListeners();
      return audio;
    } catch (e) {
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('audio_record_stop_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 丢弃刚录完的结果（用户在保存确认里点“取消”后调用）：
  /// 清掉路径 / 时长 / 大小等展示态，文件本身由调用方删除。
  void clearLastRecordingResult() {
    recordedPath = null;
    recordedDuration = null;
    recordedSizeBytes = null;
    albumSaved = false;
    albumAssetId = null;
    albumErrorCode = null;
    albumErrorMessage = null;
    recordedAudioPath = null;
    recordedAudioDuration = null;
    recordedAudioSizeBytes = null;
    notifyListeners();
  }

  /// 前后镜头切换（录制中不可切）。
  Future<void> switchCamera({required bool mirror}) async {
    if (recordingActive || isAudioStarting || isAudioRecording) {
      lastError = NativeCaptureException(
          'switch_busy',
          AppStrings.text(AppStrings.resolve(_languageSetting), 'switchBusy'));
      notifyListeners();
      return;
    }
    try {
      final position = await capture.switchCamera(mirror: mirror);
      isRearCamera = position == 'back';
      DiagLog.instance.log('camera_switched', {'position': position});
      notifyListeners();
    } catch (e) {
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('camera_switch_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 取消录像并删除未完成文件。
  Future<void> cancelRecording() async {
    try {
      await capture.cancelRecord();
      DiagLog.instance.log('record_cancel');
    } catch (e) {
      final err = _wrapCaptureError(e);
      lastError = err;
      DiagLog.instance.log('record_cancel_failed', {'code': err.code});
      notifyListeners();
      rethrow;
    }
  }

  /// 把任意通道异常统一包成可见的 [NativeCaptureException]，杜绝静默漏出。
  NativeCaptureException _wrapCaptureError(Object e) {
    if (e is NativeCaptureException) return e;
    final lang = AppStrings.resolve(_languageSetting);
    return NativeCaptureException(
      'channel_error',
      AppStrings.text(lang, 'recordOpErrorDetail', {
        'e': e.runtimeType.toString(),
        'd': e.toString(),
      }),
    );
  }

  /// 重来：清空进度、回到顶部并恢复监听。
  Future<void> retakeRecording() async {
    if (isStarting || isAudioStarting) return;
    if (isRecording || isAudioRecording) {
      try {
        await cancelRecording();
      } on NativeCaptureException {
        return;
      }
    }
    if (_disposed) return;
    isRecording = false;
    isStarting = false;
    isAudioRecording = false;
    isAudioStarting = false;
    _resetPauseState();
    _recordTimer?.cancel();
    _recordStartWatchdog?.cancel();
    _recordStartAt = null;
    _audioTimer?.cancel();
    _audioStartWatchdog?.cancel();
    _audioStartAt = null;
    recordedPath = null;
    recordedDuration = null;
    recordedSizeBytes = null;
    albumSaved = false;
    albumAssetId = null;
    albumErrorCode = null;
    albumErrorMessage = null;
    recordedAudioPath = null;
    recordedAudioDuration = null;
    recordedAudioSizeBytes = null;
    await reset();
  }

  /// 清空朗读进度并回到顶部。
  Future<void> reset() async {
    _completed = false;
    lastError = null;
    // 先停听写、作废旧会话，再清进度：重来只清进度不清听写，
    // 旧会话的下一条累计结果会带着重来前念过的内容，
    // 把灰字和旧位置刷回来，提词也就跟不上重念的进度了。
    _wantListening = false;
    _speechGeneration++;
    _webSimSpoken = 0;
    await speech.stop();
    model.reset();
    scroll.jumpToTop();
    if (recordingActive && !speech.isListening && !isFallback) {
      try {
        await _startListening();
      } on NativeCaptureException catch (e) {
        DiagLog.instance.log('recognition_start_failed', {'code': e.code});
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
          isStarting = false;
          _recordTimer?.cancel();
          _recordStartWatchdog?.cancel();
          _recordStartAt = null;
          _resetPauseState();
          if (path != null && path.isNotEmpty) {
            recordedPath = path;
            recordedDuration = duration;
          }
        } else if (status == 'audio_stopped') {
          isAudioRecording = false;
          isAudioStarting = false;
          _audioTimer?.cancel();
          _audioStartWatchdog?.cancel();
          _audioStartAt = null;
          _resetPauseState();
          if (path != null && path.isNotEmpty) {
            recordedAudioPath = path;
            recordedAudioDuration = duration;
          }
        } else if (status == 'audio_recording') {
          isAudioRecording = true;
          isAudioStarting = false;
        } else if (status == 'cancelled') {
          isRecording = false;
          isStarting = false;
          isAudioRecording = false;
          isAudioStarting = false;
          _resetPauseState();
          _recordTimer?.cancel();
          _recordStartWatchdog?.cancel();
          _recordStartAt = null;
          _audioTimer?.cancel();
          _audioStartWatchdog?.cancel();
          _audioStartAt = null;
        }
        notifyListeners();
      case RecognitionInfoEvent(:final locale):
        _handleLocale(locale);
      case RecognitionDiagEvent(:final event, :final fields):
        final payload = Map<String, dynamic>.from(fields)
          ..remove('type')
          ..remove('event');
        DiagLog.instance.log(event, payload);
        if (event == 'recognition_first_partial') _cancelSilentTimer();
        notifyListeners();
      case CaptureErrorEvent(:final code, :final message, :final details):
        lastError = NativeCaptureException(code, message, details);
        debugPrint('[Prompt] capture error $code: $message');
        DiagLog.instance.log('capture_error', {'code': code});
        notifyListeners();
      case AudioLevelEvent(:final level):
        micLevel = level;
        if (speech.isListening && !isPaused && !isAudioPaused && !_completed) {
          model.updateVoiceLevel(level, _readingClock.elapsedMilliseconds);
        }
        notifyListeners();
      case RecognitionEvent():
        break;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      model.resetPrediction();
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
    _disposed = true;
    _watchdog?.cancel();
    _recordTimer?.cancel();
    _recordStartWatchdog?.cancel();
    _audioTimer?.cancel();
    _audioStartWatchdog?.cancel();
    _cancelSilentTimer();
    _captureSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    speech.stop();
    speech.dispose();
    scroll.dispose();
    super.dispose();
  }
}
