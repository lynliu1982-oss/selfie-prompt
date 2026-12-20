import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 原生采集 / 识别侧抛出的异常：携带通道返回的 code、message 与可选辅助数据。
class NativeCaptureException implements Exception {
  /// 错误码，与 iOS 原生侧 `FlutterError.code` 一一对应。
  final String code;

  /// 可读的错误描述，可直接展示给用户。
  final String message;

  /// 辅助数据（如 `locale_unsupported` 时的候选语种列表）。
  final dynamic details;

  NativeCaptureException(this.code, this.message, [this.details]);

  @override
  String toString() => 'NativeCaptureException($code): $message';
}

/// 一次录像落盘结果。
class RecordedVideo {
  /// 应用 Documents 目录下的 mp4 绝对路径。
  final String path;

  /// 录像时长（秒）。
  final double duration;

  /// 文件大小（字节）；原生未回传时为 null。
  final int? fileSizeBytes;

  /// 是否已存入系统相册。
  final bool albumSaved;

  /// 相册资产标识；未保存 / 失败时为 null。
  final String? albumAssetId;

  /// 相册保存失败的错误码；成功为 null。
  final String? albumErrorCode;

  /// 相册保存失败的原始描述；成功为 null。
  final String? albumErrorMessage;

  const RecordedVideo({
    required this.path,
    required this.duration,
    this.fileSizeBytes,
    this.albumSaved = false,
    this.albumAssetId,
    this.albumErrorCode,
    this.albumErrorMessage,
  });

  factory RecordedVideo.fromMap(Map<dynamic, dynamic> map) {
    final album = map['album'];
    final albumMap = album is Map ? album : const {};
    return RecordedVideo(
      path: (map['path'] as String? ?? '').trim(),
      duration: (map['duration'] as num? ?? 0).toDouble(),
      fileSizeBytes: (map['fileSizeBytes'] as num?)?.toInt(),
      albumSaved: albumMap['saved'] == true,
      albumAssetId: albumMap['assetId'] as String?,
      albumErrorCode: albumMap['errorCode'] as String?,
      albumErrorMessage: albumMap['errorMessage'] as String?,
    );
  }
}

/// 把已落盘的视频写入系统相册的结果（用户在停止后点“保存”时才调）。
class AlbumResult {
  /// 是否已存入相册。
  final bool saved;

  /// 相册资产标识；未保存 / 失败时为 null。
  final String? assetId;

  /// 失败的错误码；成功为 null。
  final String? errorCode;

  /// 失败的原始描述；成功为 null。
  final String? errorMessage;

  const AlbumResult({
    this.saved = false,
    this.assetId,
    this.errorCode,
    this.errorMessage,
  });

  factory AlbumResult.fromMap(Map<dynamic, dynamic> map) {
    return AlbumResult(
      saved: map['saved'] == true,
      assetId: map['assetId'] as String?,
      errorCode: map['errorCode'] as String?,
      errorMessage: map['errorMessage'] as String?,
    );
  }
}

/// 一次纯音频录制落盘结果（.m4a，不进相册）。
class RecordedAudio {
  /// 应用 Documents 目录下的 m4a 绝对路径。
  final String path;

  /// 录音时长（秒）。
  final double duration;

  /// 文件大小（字节）；原生未回传时为 null。
  final int? fileSizeBytes;

  const RecordedAudio({
    required this.path,
    required this.duration,
    this.fileSizeBytes,
  });

  factory RecordedAudio.fromMap(Map<dynamic, dynamic> map) {
    return RecordedAudio(
      path: (map['path'] as String? ?? '').trim(),
      duration: (map['duration'] as num? ?? 0).toDouble(),
      fileSizeBytes: (map['fileSizeBytes'] as num?)?.toInt(),
    );
  }
}

/// 识别语种与引擎类型信息（只由原生解析后回传，Dart 不自行猜测语种）。
class RecognitionLocale {
  /// BCP-47 标识符，如 `zh-CN`、`en-US`。
  final String locale;

  /// `true` 走设备端识别；`false` 回退系统默认（在线）。
  final bool onDevice;

  /// 展示名，如「中文（设备端）」「English（在线）」。
  final String displayName;

  const RecognitionLocale({
    required this.locale,
    required this.onDevice,
    required this.displayName,
  });

  factory RecognitionLocale.fromMap(Map<dynamic, dynamic> map) {
    return RecognitionLocale(
      locale: (map['locale'] as String? ?? '').trim(),
      onDevice: map['onDevice'] == true,
      displayName: (map['displayName'] as String? ?? '').trim(),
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

  /// 音频回调块数（taps）与成功 append 给识别请求的块数（buffers）。
  final int taps;
  final int buffers;

  const RecognitionEvent({
    required this.text,
    required this.isFinal,
    this.taps = 0,
    this.buffers = 0,
  });
}

/// 识别语种 / 引擎类型信息变更（启动成功、切换时回推）。
class RecognitionInfoEvent extends CaptureEvent {
  final RecognitionLocale locale;

  const RecognitionInfoEvent({required this.locale});
}

/// 录像状态变化。
class RecordingStateEvent extends CaptureEvent {
  /// recording / stopped / cancelled。
  final String status;
  final String? path;
  final double? duration;

  const RecordingStateEvent({required this.status, this.path, this.duration});
}

/// 原生侧诊断事件：透传 recognition_* 埋点，Dart 落 diag.log。
class RecognitionDiagEvent extends CaptureEvent {
  final String event;
  final Map<String, dynamic> fields;

  const RecognitionDiagEvent({required this.event, this.fields = const {}});
}

/// 识别 tap 同一缓冲区算出的实时电平（0~1），用于右上角分段电平条。
class AudioLevelEvent extends CaptureEvent {
  final double level;

  const AudioLevelEvent({required this.level});
}

/// 原生侧错误事件（code + message，可选辅助数据）。
class CaptureErrorEvent extends CaptureEvent {
  final String code;
  final String message;
  final dynamic details;

  const CaptureErrorEvent({
    required this.code,
    required this.message,
    this.details,
  });
}

/// 封装 iOS 原生通道：
/// - MethodChannel `selfie_prompt/capture`
/// - EventChannel `selfie_prompt/capture_events`
///
/// 所有失败都以 [NativeCaptureException] 抛出（含 code/message），
/// 不允许静默降级。通道调用统一加超时，超时与未注册 / 其他异常都转成可见错误。
class NativeCaptureService {
  static const MethodChannel _methodChannel = MethodChannel(
    'selfie_prompt/capture',
  );
  static const EventChannel _eventChannel = EventChannel(
    'selfie_prompt/capture_events',
  );

  /// 单次通道调用超时（秒）。
  static const Duration callTimeout = Duration(seconds: 5);

  static final Stream<CaptureEvent> _eventStream =
      _eventChannel.receiveBroadcastStream().map(_decodeEvent);

  // ---- 网页预览模拟态（只在 kIsWeb 时使用，iOS 不走这里）----
  // 浏览器没有原生采集会话：录制只切换界面状态（计时照常走），
  // 识别返回固定语种，收音条用电平模拟动画（假数据跳动）。
  static final StreamController<CaptureEvent> _webEvents =
      StreamController<CaptureEvent>.broadcast();
  static Timer? _webLevelTimer;
  static bool _webRecording = false;
  static bool _webAudioRecording = false;
  static DateTime? _webRecordStart;
  static DateTime? _webAudioStart;
  static bool _webRear = false;
  static double _webPhase = 0;
  static final math.Random _webRandom = math.Random();

  static void _ensureWebLevelTimer() {
    _webLevelTimer ??= Timer.periodic(const Duration(milliseconds: 120), (_) {
      // 只在录制中发模拟电平；停录后由 stop/cancel 单独发一次 0，
      // 闲置时不发，避免无意义重建。
      final active = _webRecording || _webAudioRecording;
      if (!active || _webEvents.isClosed) return;
      _webPhase += 0.55;
      final level = (0.42 +
              0.28 * math.sin(_webPhase) +
              0.18 * _webRandom.nextDouble())
          .clamp(0.0, 1.0);
      _webEvents.add(AudioLevelEvent(level: level));
    });
  }

  static void _emitWebLevel(double level) {
    if (!_webEvents.isClosed) {
      _webEvents.add(AudioLevelEvent(level: level));
    }
  }

  /// 申请相机 / 麦克风 / 语音识别权限，返回各项是否授予。
  Future<Map<String, bool>> requestAuth() async {
    if (kIsWeb) {
      return {'camera': true, 'microphone': true, 'speech': true};
    }
    final raw = await _invokeMap('requestAuth');
    return raw.map((key, value) => MapEntry(key, value == true));
  }

  /// 开始录像（前置视频 + 麦克风音频，写 H.264/AAC mp4）。
  Future<void> prepareExposure() async {
    if (!kIsWeb) await _methodChannel.invokeMethod<void>('prepareExposure');
  }

  Future<void> startRecord() async {
    if (kIsWeb) {
      _webRecording = true;
      _webRecordStart = DateTime.now();
      _ensureWebLevelTimer();
      return;
    }
    return _invokeVoid('startRecord');
  }

  /// 暂停录像：结束当前分段（不断开采集会话），继续时新起一段，
  /// 停止时原生把各段拼成一个文件。
  Future<void> pauseRecord() async {
    if (kIsWeb) return;
    return _invokeVoid('pauseRecord');
  }

  /// 继续录像：新起一段。
  Future<void> resumeRecord() async {
    if (kIsWeb) return;
    return _invokeVoid('resumeRecord');
  }

  /// 暂停纯音频录制（分段录，同录像）。
  Future<void> pauseAudioRecord() async {
    if (kIsWeb) return;
    return _invokeVoid('pauseAudioRecord');
  }

  /// 继续纯音频录制：新起一段。
  Future<void> resumeAudioRecord() async {
    if (kIsWeb) return;
    return _invokeVoid('resumeAudioRecord');
  }

  /// 指定识别语种（BCP-47，如 'zh-CN'）；传 null 恢复跟随系统。
  /// 下次启动识别（含重启）即按该语种建识别器。
  Future<void> setRecognitionLocale(String? locale) async {
    if (kIsWeb) return;
    return _invokeVoid('setRecognitionLocale', {'locale': locale});
  }

  /// 停止录像，返回保存路径、时长与文件大小；相册此时尚未保存
  /// （用户在停止后的确认框点“保存”才调 [saveVideoToPhotos] 写相册）。
  Future<RecordedVideo> stopRecord() async {
    if (kIsWeb) {
      final duration = _webRecordStart == null
          ? 0.0
          : DateTime.now().difference(_webRecordStart!).inMilliseconds /
              1000.0;
      _webRecording = false;
      _webRecordStart = null;
      _emitWebLevel(0);
      // 网页没有真实文件：返回占位路径与估算大小，只供界面展示。
      return RecordedVideo(
        path: 'web-preview.mp4',
        duration: duration,
        fileSizeBytes: (duration * 150000).toInt(),
        albumSaved: false,
      );
    }
    final raw = await _invokeMap('stopRecord');
    return RecordedVideo.fromMap(raw);
  }

  /// 把已落盘的视频写入系统相册（addOnly），返回是否成功与资产标识。
  Future<AlbumResult> saveVideoToPhotos(String path) async {
    if (kIsWeb) {
      return const AlbumResult(
        saved: false,
        errorCode: 'web_preview',
        errorMessage: '网页预览不支持保存到相册',
      );
    }
    final raw = await _invokeMap('saveVideoToPhotos', {'path': path});
    return AlbumResult.fromMap(raw);
  }

  /// 从系统相册删除一条视频（按资产标识）。返回是否删掉；
  /// 权限不足 / 找不到资产时返回 false，不抛错。
  /// 首次删除会弹相册完整权限框，等用户选择需要留足时间。
  Future<bool> deleteFromAlbum(String assetId) async {
    if (kIsWeb) return false;
    try {
      final raw = await _invokeMap('deleteFromAlbum', {'assetId': assetId});
      return raw['deleted'] == true;
    } on NativeCaptureException {
      return false;
    }
  }

  /// 保存时取当前地名（城市名，如“怡保城”）：定位一次 + 反查。
  /// 权限拒绝 / 定位关了 / 反查不到时返回 null，不抛错、不打断保存。
  Future<String?> getCurrentPlaceName() async {
    if (kIsWeb) return null;
    try {
      final raw = await _invokeRaw('getCurrentPlaceName');
      if (raw is String && raw.trim().isNotEmpty) return raw.trim();
      return null;
    } on NativeCaptureException {
      return null;
    }
  }

  /// 用系统播放器全屏预览已保存的媒体（视频 mp4 / 音频 m4a）。
  Future<void> previewMedia(String path) async {
    if (kIsWeb) return;
    return _invokeVoid('previewMedia', {'path': path});
  }

  /// 已保存视频的缩略图（JPEG 字节）：原生取视频约第 1 秒那一帧，
  /// 第一次生成后缓存。失败返回 null，界面显示占位图。
  Future<Uint8List?> getVideoThumbnail(String path) async {
    if (kIsWeb) return null;
    try {
      final raw = await _invokeRaw('getVideoThumbnail', {'path': path});
      if (raw is Uint8List) return raw;
      return null;
    } on NativeCaptureException {
      return null;
    }
  }

  /// 开始纯音频录制（只录麦克风，落盘 .m4a）。
  Future<void> startAudioRecord() async {
    if (kIsWeb) {
      _webAudioRecording = true;
      _webAudioStart = DateTime.now();
      _ensureWebLevelTimer();
      return;
    }
    return _invokeVoid('startAudioRecord');
  }

  /// 停止纯音频录制，返回保存路径、时长与文件大小。
  Future<RecordedAudio> stopAudioRecord() async {
    if (kIsWeb) {
      final duration = _webAudioStart == null
          ? 0.0
          : DateTime.now().difference(_webAudioStart!).inMilliseconds /
              1000.0;
      _webAudioRecording = false;
      _webAudioStart = null;
      _emitWebLevel(0);
      return RecordedAudio(
        path: 'web-preview.m4a',
        duration: duration,
        fileSizeBytes: (duration * 32000).toInt(),
      );
    }
    final raw = await _invokeMap('stopAudioRecord');
    return RecordedAudio.fromMap(raw);
  }

  /// 前后镜头切换，返回切换后的镜头（"front" / "back"）。
  /// [mirror] 为前置时的镜像偏好；后置不做镜像。
  Future<String> switchCamera({required bool mirror}) async {
    if (kIsWeb) {
      _webRear = !_webRear;
      return _webRear ? 'back' : 'front';
    }
    final raw = await _invokeMap('switchCamera', {'mirror': mirror});
    return (raw['position'] as String? ?? 'front').trim();
  }

  /// 取消录像并删除未完成的文件。
  Future<void> cancelRecord() async {
    if (kIsWeb) {
      _webRecording = false;
      _webAudioRecording = false;
      _webRecordStart = null;
      _webAudioStart = null;
      _emitWebLevel(0);
      return;
    }
    return _invokeVoid('cancelRecord');
  }

  Future<void> setPreviewMirror(bool mirror) async {
    if (kIsWeb) return;
    return _invokeVoid('setPreviewMirror', {'mirror': mirror});
  }

  /// 仅解析当前系统语言对应的识别语种，不启动识别任务。
  Future<RecognitionLocale> getRecognitionLocale() async {
    if (kIsWeb) {
      // 网页没有 SFSpeech：固定回中文在线语种，只供语种 chip 展示。
      return const RecognitionLocale(
        locale: 'zh-CN',
        onDevice: false,
        displayName: '中文（在线）',
      );
    }
    final raw = await _invokeMap('getRecognitionLocale');
    return RecognitionLocale.fromMap(raw);
  }

  /// 开始流式语音识别（语种跟随系统首选语言，partial results）。
  /// 每次调用都由原生重新解析语种，返回本次使用的语种与引擎类型。
  Future<RecognitionLocale> startRecognition() async {
    if (kIsWeb) {
      // 网页不做真识别：只返回语种、不推识别文本，提词页进入监听态；
      // 20 秒无内容会出“没听到声音”提示，手动拖动仍可看滚动。
      return const RecognitionLocale(
        locale: 'zh-CN',
        onDevice: false,
        displayName: '中文（在线）',
      );
    }
    final raw = await _invokeMap('startRecognition');
    return RecognitionLocale.fromMap(raw);
  }

  /// 停止语音识别。
  Future<void> stopRecognition() async {
    if (kIsWeb) return;
    return _invokeVoid('stopRecognition');
  }

  /// 订阅原生事件流（识别文本 / 语种信息 / 录像状态 / 错误）。
  /// 网页返回模拟电平流（录制中跳动，停录归零），不接原生通道。
  Stream<CaptureEvent> events() {
    if (kIsWeb) {
      _ensureWebLevelTimer();
      return _webEvents.stream;
    }
    return _eventStream;
  }

  Future<void> _invokeVoid(String method, [Object? arguments]) async {
    await _invokeRaw(method, arguments);
  }

  Future<Map<dynamic, dynamic>> _invokeMap(String method,
      [Object? arguments]) async {
    final result = await _invokeRaw(method, arguments);
    if (result is Map) return result;
    return <dynamic, dynamic>{};
  }

  Future<dynamic> _invokeRaw(String method, [Object? arguments]) async {
    final timeout = method == 'startRecognition'
        ? const Duration(minutes: 3)
        : method == 'saveVideoToPhotos' || method == 'deleteFromAlbum'
            // 首次保存 / 删除会弹系统相册权限框，等用户点允许需要留足时间。
            ? const Duration(seconds: 60)
            : method == 'stopRecord' || method == 'stopAudioRecord'
                // 暂停过要分段合并导出，长录像也可能多花几秒，留足时间。
                ? const Duration(seconds: 60)
                : method == 'getCurrentPlaceName'
                // 首次取地名会弹定位权限框，等用户选择需要留足时间。
                ? const Duration(seconds: 30)
                : callTimeout;
    try {
      return await _methodChannel
          .invokeMethod(method, arguments)
          .timeout(timeout, onTimeout: throwTimeout);
    } on PlatformException catch (e) {
      throw NativeCaptureException(e.code, e.message ?? '未知错误', e.details);
    } on MissingPluginException {
      throw NativeCaptureException('missing_plugin', '原生通道未注册：$method');
    } on TimeoutException {
      throw NativeCaptureException(
        'channel_timeout',
        '原生调用超时（${timeout.inSeconds} 秒）：$method',
        {'method': method},
      );
    } catch (e) {
      throw NativeCaptureException(
        'channel_error',
        '通道调用异常：$method，${e.runtimeType}',
        {'method': method},
      );
    }
  }

  static Never throwTimeout() => throw TimeoutException('channel timeout');

  static CaptureEvent _decodeEvent(dynamic raw) {
    if (raw is! Map) {
      return const CaptureErrorEvent(code: 'bad_event', message: '通道事件格式不正确');
    }
    final map = Map<dynamic, dynamic>.from(raw);
    switch (map['type']) {
      case 'recognition':
        return RecognitionEvent(
          text: (map['text'] as String? ?? ''),
          isFinal: map['isFinal'] == true,
          taps: (map['taps'] as num?)?.toInt() ?? 0,
          buffers: (map['buffers'] as num?)?.toInt() ?? 0,
        );
      case 'recognition_info':
        return RecognitionInfoEvent(locale: RecognitionLocale.fromMap(map));
      case 'recording':
        return RecordingStateEvent(
          status: (map['status'] as String? ?? 'unknown'),
          path: map['path'] as String?,
          duration: (map['duration'] as num?)?.toDouble(),
        );
      case 'audio_level':
        return AudioLevelEvent(
          level: ((map['level'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
        );
      case 'recognition_diag':
        return RecognitionDiagEvent(
          event: (map['event'] as String? ?? 'unknown'),
          fields: Map<String, dynamic>.from(map),
        );
      case 'error':
        return CaptureErrorEvent(
          code: (map['code'] as String? ?? 'unknown'),
          message: (map['message'] as String? ?? '未知错误'),
          details: map['details'],
        );
      default:
        return CaptureErrorEvent(
          code: 'bad_event',
          message: '未知事件类型：${map['type']}',
        );
    }
  }
}
