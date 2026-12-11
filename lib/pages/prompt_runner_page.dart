import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../alignment/text_normalizer.dart';
import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../capture/record_format.dart';
import '../coordinator/selfie_prompt_controller.dart';
import '../data/local_file.dart';
import '../data/prompt_library.dart';
import '../data/saved_recordings.dart';
import '../diag/diag_log.dart';
import '../i18n/app_strings.dart';
import '../prompt/prompt_text_view.dart';

/// 提词页：全屏前置相机（原生 PlatformView）+ 底部磨砂浮层提示词。
class PromptRunnerPage extends StatefulWidget {
  final PromptLibrary library;
  final PromptItem item;

  const PromptRunnerPage({
    super.key,
    required this.library,
    required this.item,
  });

  @override
  State<PromptRunnerPage> createState() => _PromptRunnerPageState();
}

class _PromptRunnerPageState extends State<PromptRunnerPage> {
  static const _floatingPrompt = MethodChannel('selfie_prompt/floating_prompt');
  late final SelfiePromptController _controller;
  bool _floatingActive = false;
  bool _floatingStarting = false;
  int? _lastFloatingReadPrefix;
  int _floatingOffset = 0;
  bool? _lastFloatingListening;
  bool? _lastFloatingAutoScroll;
  final _currentSentenceKey = GlobalKey();
  // 上次已对齐到的句；-1 表示尚未对齐过，首句加载时也要走一次 alignTo 居中。
  int _lastScrolledSentence = -1;
  String? _shownErrorKey;
  String? _previewError;
  String? _initError;
  bool _firstFrameLogged = false;
  Timer? _uiRefreshTimer;

  /// 齿轮下拉面板是否展开；语言子列表是否展开。
  bool _settingsOpen = false;
  bool _languageOpen = false;

  /// 齿轮下拉挂在 Overlay 上（盖在提词、浮层、原生预览之上），而不放在 Stack 里。
  /// 构建 41 只把下拉移到 Stack 最后，真机上语言网格还是会被提词压住点不到，
  /// 根因是 Stack 内层级敌不过提词滚动区与原生预览的合成顺序；Overlay 是全 App
  /// 最上层，能彻底保证语言网格盖在提词上面、12 个都能点到。
  OverlayEntry? _settingsOverlay;

  /// 下拉在 Overlay 里，父级每次 setState 都要顺带刷新它，否则语言展开、
  /// 开关状态、录像/录音页切换时下拉不同步。
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _settingsOverlay?.markNeedsBuild();
  }

  void _insertSettingsOverlay() {
    _removeSettingsOverlay();
    final entry = OverlayEntry(
      builder: (context) {
        final top = _controller.audioActive ? 64.0 : 104.0;
        // 下拉总高（约 444）比齿轮到提词板的距离长，短屏上底部会被视口裁掉、
        // 看着像被提词板压住；限高＋可滚，正常屏上一点不变。
        final maxHeight = MediaQuery.of(context).size.height - top - 16;
        return Positioned(
          top: top,
          right: 16,
          child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                child: _buildSettingsDropdown(),
              ),
            ),
          ),
        );
      },
    );
    _settingsOverlay = entry;
    Overlay.of(context).insert(entry);
  }

  void _removeSettingsOverlay() {
    _settingsOverlay?.remove();
    _settingsOverlay = null;
  }

  AppSettings get _settings => widget.library.settings;

  /// 当前界面文案语言码（设置跟随系统时按设备语言解析）。
  String get _lang => AppStrings.resolve(_settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  void _toggleSettings() {
    final willOpen = !_settingsOpen;
    setState(() {
      _settingsOpen = willOpen;
      if (!willOpen) _languageOpen = false;
    });
    if (willOpen) {
      _insertSettingsOverlay();
    } else {
      _removeSettingsOverlay();
    }
  }

  void _closeSettings() {
    if (!_settingsOpen && !_languageOpen) return;
    setState(() {
      _settingsOpen = false;
      _languageOpen = false;
    });
    _removeSettingsOverlay();
  }

  Widget _buildSettingsDropdown() {
    return _SettingsDropdown(
      settings: _settings,
      lang: _lang,
      isRearCamera: _controller.isRearCamera,
      languageOpen: _languageOpen,
      // 录音页没有镜头画面，镜像和翻转镜头不显示；录像页照常显示。
      showCameraItems: !_controller.audioActive,
      onFontSize: (size) =>
          _updateSettings(_settings.copyWith(fontSize: size)),
      onToggleMirror: _toggleMirror,
      onToggleAutoScroll: () => _updateSettings(
        _settings.copyWith(autoScroll: !_settings.autoScroll),
      ),
      onToggleCamera: _toggleCamera,
      onToggleLanguageList: () =>
          setState(() => _languageOpen = !_languageOpen),
      onLanguage: (code) {
        setState(() => _languageOpen = false);
        _updateSettings(_settings.copyWith(language: code));
      },
    );
  }

  @override
  void initState() {
    super.initState();
    DiagLog.instance.log('runner_pushed', {'itemId': widget.item.id});
    DiagLog.instance.log('runner_page_open', {'itemId': widget.item.id});
    _controller = SelfiePromptController(promptText: widget.item.text);
    _controller.addListener(_onControllerChanged);
    if (_supportsFloatingPrompt) {
      _floatingPrompt.setMethodCallHandler((call) async {
        if (call.method == 'closed' && mounted) {
          setState(() => _floatingActive = false);
        }
      });
    }
    try {
      _controller.setup();
      // 界面语言同步给原生识别语种（跟随系统时不覆盖）。
      unawaited(_controller.setRecognitionLanguage(_settings.language));
    } catch (e, stack) {
      _initError = '${e.runtimeType}: ${e.toString()}';
      DiagLog.instance.log('runner_setup_thrown', {
        'error': e.runtimeType.toString(),
        'message': e.toString(),
        'stack': stack.toString().split('\n').take(5).join(' | '),
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_firstFrameLogged) return;
      _firstFrameLogged = true;
      if (!mounted) return;
      DiagLog.instance.log('runner_firstframe', {'itemId': widget.item.id});
    });
    // 页面自己起 100ms 定时器直接读录制态 / 时长刷新，事件丢了读秒也在走。
    _uiRefreshTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      if (_controller.recordingActive ||
          _controller.isAudioStarting ||
          _controller.isAudioRecording) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _removeSettingsOverlay();
    _uiRefreshTimer?.cancel();
    if (_supportsFloatingPrompt) {
      _floatingPrompt.setMethodCallHandler(null);
      if (_floatingActive || _floatingStarting) unawaited(_stopFloatingPrompt());
    }
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) => _onControllerChanged());
      return;
    }
    setState(() {});
    _syncFloatingPrompt();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _showErrorIfNeeded();
      _syncPreviewError();
      if (!_settings.autoScroll || _controller.scroll.autoScrollPaused) return;
      final sentence = _controller.model.currentSegmentIndex;
      // 重来后回到第 0 句、已读前缀归零时也要重新居中（_lastScrolledSentence 可能已是 0）。
      final atStart = sentence == 0 && _controller.model.readPrefix == 0;
      if (sentence == _lastScrolledSentence && !atStart) return;
      final row = _currentSentenceKey.currentContext?.findRenderObject();
      if (row == null) return;
      _lastScrolledSentence = sentence;
      _controller.scroll.alignTo(row);
    });
  }

  void _showErrorIfNeeded() {
    final err = _controller.lastError;
    if (err == null) return;
    final key = '${err.code}|${err.message}';
    if (key == _shownErrorKey) return;
    _shownErrorKey = key;
    final detail = _detailText(err.details);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(detail.isEmpty ? '${err.message}（${err.code}）' : detail),
      ),
    );
  }

  String _detailText(dynamic details) {
    if (details is Map && details['candidates'] is List) {
      final candidates = (details['candidates'] as List).join('、');
      return '${_controller.lastError?.message}（${_controller.lastError?.code}）\n${AppStrings.text(_lang, 'triedCandidates', {'c': candidates})}';
    }
    return '';
  }

  /// 同步平台预览失败状态：预览创建失败时展示可见兜底占位，不白屏。
  void _syncPreviewError() {
    final err = _controller.lastError;
    final failed = err != null && err.code == 'preview_setup_failed';
    final next = failed ? '${err.message}（${err.code}）' : null;
    if (next != _previewError) {
      setState(() => _previewError = next);
      if (failed) DiagLog.instance.log('preview_failed', {'code': err.code});
    }
  }

  void _showError(NativeCaptureException e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('${e.message}（${e.code}）')));
  }

  Future<void> _onPrimary() async {
    try {
      await _controller.primaryAction();
    } on NativeCaptureException catch (e) {
      _showError(e);
    }
  }

  /// 停止后确认保存：必须二选一，点框外不关闭；返回 true=保存，false=取消。
  Future<bool> _confirmSave({
    required String title,
    required String content,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(title, style: const TextStyle(fontSize: 17)),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_t('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_t('save')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _deleteFile(String path) async {
    // 网页预览没有本地文件，localFileDelete 在 web 上为空操作。
    await localFileDelete(path);
  }

  Future<void> _toggleRecord() async {
    if (_controller.isAudioStarting || _controller.isAudioRecording) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('stopAudioFirst'))),
      );
      return;
    }
    // 启动中再点不是取消，只是还没起起来：提示等一下，不打断启动。
    if (_controller.isStarting) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('startingVideoWait'))),
      );
      return;
    }
    DiagLog.instance.log('record_tap', {'recording': _controller.isRecording});
    try {
      if (_controller.isRecording) {
        final video = await _controller.stopRecording();
        if (video != null && mounted) {
          final size = formatFileSize(video.fileSizeBytes, _lang);
          final save = await _confirmSave(
            title: _t('saveVideoTitle'),
            content: _t('saveVideoContent', {
              'd': video.duration.toStringAsFixed(1),
              's': size,
            }),
          );
          if (!mounted) return;
          if (save) {
            try {
              final album = await _controller.saveVideoToAlbum(video.path);
              final location =
                  await NativeCaptureService().getCurrentPlaceName();
              await SavedRecordings.instance.add(SavedItem(
                id: video.path.split('/').last,
                kind: 'video',
                path: video.path,
                assetId: album.assetId,
                duration: video.duration,
                sizeBytes: video.fileSizeBytes ?? 0,
                createdAtMs: DateTime.now().millisecondsSinceEpoch,
                promptTitle: widget.item.title,
                location: location,
              ));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    album.saved
                        ? _t('videoSaved')
                        : _t('videoSavedNoAlbum', {
                            'e': album.errorMessage ?? album.errorCode ?? '',
                          }),
                  ),
                ),
              );
            } on NativeCaptureException catch (e) {
              _showError(e);
            }
          } else {
            await _deleteFile(video.path);
            _controller.clearLastRecordingResult();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(_t('saveCancelledVideo'))),
            );
          }
        }
      } else {
        await _controller.startRecording();
      }
    } catch (e) {
      final err = e is NativeCaptureException
          ? e
          : NativeCaptureException(
              'channel_error',
              _t('recordOpError', {'e': e.runtimeType.toString()}),
            );
      _showError(err);
    }
  }

  Future<void> _toggleAudioRecord() async {
    if (_controller.recordingActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('stopVideoFirst'))),
      );
      return;
    }
    // 点“开始录音”后正在启动时，再点红色按钮不是取消：提示等一下，
    // 否则启动会被打断，看起来就像“要点两次才开始录”。
    if (_controller.isAudioStarting) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('startingAudioWait'))),
      );
      return;
    }
    DiagLog.instance.log('audio_record_tap', {'recording': _controller.isAudioRecording});
    try {
      if (_controller.isAudioRecording) {
        final audio = await _controller.stopAudioRecording();
        if (audio != null && mounted) {
          final size = formatFileSize(audio.fileSizeBytes, _lang);
          final save = await _confirmSave(
            title: _t('saveAudioTitle'),
            content: _t('saveAudioContent', {
              'd': audio.duration.toStringAsFixed(1),
              's': size,
            }),
          );
          if (!mounted) return;
          if (save) {
            final location =
                await NativeCaptureService().getCurrentPlaceName();
            await SavedRecordings.instance.add(SavedItem(
              id: audio.path.split('/').last,
              kind: 'audio',
              path: audio.path,
              duration: audio.duration,
              sizeBytes: audio.fileSizeBytes ?? 0,
              createdAtMs: DateTime.now().millisecondsSinceEpoch,
              promptTitle: widget.item.title,
              location: location,
            ));
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(_t('audioSaved')),
              ),
            );
          } else {
            await _deleteFile(audio.path);
            _controller.clearLastRecordingResult();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(_t('saveCancelledAudio'))),
            );
          }
        }
      } else {
        await _controller.startAudioRecording();
      }
    } catch (e) {
      final err = e is NativeCaptureException
          ? e
          : NativeCaptureException(
              'channel_error',
              _t('audioOpError', {'e': e.runtimeType.toString()}),
            );
      _showError(err);
    }
  }

  /// 重来：提示词回到开头、计时清零，重新开始录。
  /// 正在录音时先走正常停止（弹保存确认），停完再回到开头；
  /// 启动中不打断，只提示等一下。
  Future<void> _restartPrompt() async {
    if (_controller.isAudioStarting) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('startingAudioWait'))),
      );
      return;
    }
    if (_controller.isAudioRecording) {
      await _toggleAudioRecord();
      // 停完还显示在录（比如停止失败）就不重置，等用户处理完再说。
      if (_controller.isAudioRecording) return;
    }
    await _controller.reset();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_t('backToStart'))),
    );
  }

  /// 暂停 / 继续录像（只在已在录时出现；启动中点它无动作）。
  Future<void> _togglePause() async {
    try {
      if (_controller.isPaused) {
        await _controller.resumeRecording();
      } else {
        await _controller.pauseRecording();
      }
    } on NativeCaptureException catch (e) {
      _showError(e);
    }
  }

  /// 暂停 / 继续录音。
  Future<void> _toggleAudioPause() async {
    try {
      if (_controller.isAudioPaused) {
        await _controller.resumeAudioRecording();
      } else {
        await _controller.pauseAudioRecording();
      }
    } on NativeCaptureException catch (e) {
      _showError(e);
    }
  }

  /// 切到录音页：只切换页面，不自动开录；到了录音页点录音才开始录。
  void _enterAudioMode() {
    if (_controller.recordingActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('stopVideoBeforeAudio'))),
      );
      return;
    }
    _controller.enterAudioMode();
  }

  /// 切回录像页：只切换页面；正在录音时先拦住。
  void _exitAudioMode() {
    if (_controller.isAudioStarting || _controller.isAudioRecording) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('stopAudioBeforeVideo'))),
      );
      return;
    }
    _controller.exitAudioMode();
  }

  Future<void> _toggleCamera() async {
    if (_controller.recordingActive ||
        _controller.isAudioStarting ||
        _controller.isAudioRecording) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('cannotSwitchWhileRecording'))),
      );
      return;
    }
    try {
      await _controller.switchCamera(mirror: _settings.mirror);
    } on NativeCaptureException catch (e) {
      _showError(e);
    }
  }

  Future<void> _updateSettings(AppSettings settings) async {
    await widget.library.updateSettings(settings);
    // 语言变化同步给原生识别语种（正在监听时重启识别任务）。
    unawaited(_controller.setRecognitionLanguage(settings.language));
    if (mounted) {
      setState(() {});
      _syncFloatingPrompt();
    }
  }

  bool get _supportsFloatingPrompt =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  int _currentPromptOffset() {
    final model = _controller.model;
    final index = model.currentSegmentIndex;
    if (model.segments.isEmpty) return 0;
    var offset = 0;
    for (var i = 0; i < index; i++) {
      offset += model.segments[i].text.length;
    }
    final segment = model.segments[index];
    final readInSegment = model.readPrefix - segment.normStart;
    var normalized = 0;
    for (final rune in segment.text.runes) {
      final character = String.fromCharCode(rune);
      normalized += TextNormalizer.normalize(character).length;
      if (normalized > readInSegment) break;
      offset += character.length;
    }
    return offset;
  }

  void _syncFloatingPrompt() {
    if (!_floatingActive) return;
    final prefix = _controller.model.readPrefix;
    final listening = _controller.isListening;
    final autoScroll = _settings.autoScroll;
    if (prefix == _lastFloatingReadPrefix &&
        listening == _lastFloatingListening &&
        autoScroll == _lastFloatingAutoScroll) {
      return;
    }
    if (prefix != _lastFloatingReadPrefix) {
      _floatingOffset = _currentPromptOffset();
    }
    _lastFloatingReadPrefix = prefix;
    _lastFloatingListening = listening;
    _lastFloatingAutoScroll = autoScroll;
    unawaited(_updateFloatingPrompt(_floatingOffset, listening, autoScroll));
  }

  Future<void> _updateFloatingPrompt(
    int offset,
    bool listening,
    bool autoScroll,
  ) async {
    try {
      await _floatingPrompt.invokeMethod<void>('update', {
        'offset': offset,
        'listening': listening,
        'autoScroll': autoScroll,
      });
    } on PlatformException catch (error) {
      DiagLog.instance.log('floating_prompt_update_failed', {'code': error.code});
    }
  }

  Future<void> _toggleFloatingPrompt() async {
    if (_floatingStarting) return;
    if (_floatingActive) {
      await _stopFloatingPrompt();
      return;
    }
    setState(() => _floatingStarting = true);
    try {
      await _floatingPrompt.invokeMethod<void>('start', {
        'text': _controller.model.fullText,
        'offset': _currentPromptOffset(),
        'fontSize': _settings.fontSize,
        'autoScroll': _settings.autoScroll,
        'listening': _controller.isListening,
      });
      if (!mounted) return;
      _lastFloatingReadPrefix = null;
      setState(() => _floatingActive = true);
      _syncFloatingPrompt();
      unawaited(_controller.ensureListeningForRecording());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_t('floatingPromptHint'))),
      );
    } on PlatformException catch (error) {
      if (error.code != 'cancelled') {
        _showError(NativeCaptureException(
          error.code, error.message ?? '无法开启悬浮提词',
        ));
      }
    } finally {
      if (mounted) setState(() => _floatingStarting = false);
    }
  }

  Future<void> _stopFloatingPrompt() async {
    try {
      await _floatingPrompt.invokeMethod<void>('stop');
    } on PlatformException catch (error) {
      _showError(NativeCaptureException(
        error.code, error.message ?? '无法关闭悬浮提词',
      ));
    }
  }

  Future<void> _toggleMirror() async {
    final mirror = !_settings.mirror;
    try {
      await _controller.capture.setPreviewMirror(mirror);
      await _updateSettings(_settings.copyWith(mirror: mirror));
    } on NativeCaptureException catch (error) {
      if (mounted) _showError(error);
    }
  }

  /// 录音模式全屏提词：无镜头画面，提示词占满全屏，
  /// 底部是重来＋录音按钮＋切到录像；没在录时录音按钮是“开始录音”。
  Widget _buildAudioMode() {
    final fontSize = (_settings.fontSize + 6).clamp(14.0, 34.0);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // 底部不留安全区：工具栏底边以屏幕底边为准，和录像页 _PromptSheet 同基准，
          // 这样两页工具栏底边 Y 才能对齐；顶部安全区照常保留。
          SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: _controller.isAudioRecording ||
                                        _controller.isAudioStarting
                                    ? const Color(0xFFE53935)
                                    : Colors.white54,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _controller.isAudioStarting
                                  ? _t('startingAudio')
                                  : _controller.isAudioRecording
                                      ? _controller.isAudioPaused
                                          ? '${_t('paused')} ${formatRecordElapsed(_controller.audioRecordElapsed)}'
                                          : '${_t('audioRecording')} ${formatRecordElapsed(_controller.audioRecordElapsed)}'
                                      : _t('audioNotStarted'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      // 收音条已移到控制面板下面，顶栏只剩状态文字＋齿轮。
                      _IconCircleButton(
                        icon: Icons.settings,
                        yellowBackground: true,
                        onTap: _toggleSettings,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Stack(
                      children: [
                        GestureDetector(
                          onTap: _closeSettings,
                          onVerticalDragStart:
                              _controller.scroll.handleDragStart,
                          onVerticalDragEnd: _controller.scroll.handleDragEnd,
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              // 上下各留半个视口高，让第一行和最后一行也能居中。
                              final centerPadding = constraints.maxHeight / 2;
                              return SingleChildScrollView(
                                controller:
                                    _controller.scroll.scrollController,
                                child: PromptSentenceList(
                                  model: _controller.model,
                                  fontSize: fontSize,
                                  currentSentenceKey: _currentSentenceKey,
                                  centerPadding: centerPadding,
                                ),
                              );
                            },
                          ),
                        ),
                        // 固定黄标：钉在提词板正中间左侧，像一把标尺；
                        // 文字滚动经过它，黄标本身不动。
                        IgnorePointer(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              width: 3,
                              height: fontSize * 1.6,
                              color: kAccentYellow,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // 工具栏底边到屏幕底边 47，两页一致（录像页：面板→6→收音条 26→6→进度条 3→底 padding 6；
                // 录音页：面板→6→收音条 26→底 padding 15）；提示文字已删，不再显示。
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 15),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _DarkGlass(
                        child: Padding(
                          // 保留旧边框占用的 1 个逻辑像素，按钮坐标与原来一致。
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 11,
                          ),
                          child: _ToolbarRow(
                            lang: _lang,
                            isAudio: true,
                            active: _controller.isAudioStarting ||
                                _controller.isAudioRecording,
                            pauseEnabled: _controller.isAudioRecording,
                            starting: _controller.isAudioStarting,
                            paused: _controller.isAudioPaused,
                            elapsed: _controller.audioRecordElapsed,
                            onRetake: _restartPrompt,
                            onPause: _toggleAudioPause,
                            onRecord: _toggleAudioRecord,
                            onSelectVideo: _exitAudioMode,
                            onSelectAudio: () {},
                          ),
                        ),
                      ),
                      // 收音条：从顶栏移到控制面板下面、水平居中。
                      const SizedBox(height: 6),
                      Center(
                        child: ListenableBuilder(
                          listenable: _controller,
                          builder: (context, _) =>
                              _LevelMeter(level: _controller.micLevel),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview() {
    // 网页预览：没有原生相机，UiKitView 在 web 上会抛错，改用占位画面。
    if (kIsWeb) return const _WebPreviewPlaceholder();
    // 平台预览失败时展示可见兜底占位（含失败原因），避免白屏 / 黑屏。
    if (_previewError != null) {
      return _PreviewPlaceholder(lang: _lang, message: _previewError!);
    }
    // 镜像由原生 AVCaptureVideoPreviewLayer 连接方向处理，PlatformView 外层
    // 不再套 Transform（任意 Transform 包裹 platform view 在 iOS 上易图层异常）。
    return UiKitView(
      viewType: 'selfie_prompt/preview',
      creationParams: {'mirror': _settings.mirror},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (_) {
        DiagLog.instance.log('preview_created');
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_initError != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: _PreviewPlaceholder(
          lang: _lang,
          message: _t('runnerInitFailed', {'e': _initError ?? ''}),
        ),
      );
    }
    // 录音模式：不显示镜头，全屏只放提示词。
    if (_controller.audioActive) return _buildAudioMode();
    final size = MediaQuery.of(context).size;
    final sheetHeight = size.height * 0.5;

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(child: _buildPreview()),

          // 顶部渐变，保证状态栏与浮层文字可读。
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: size.height * 0.35,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x8C000000), Color(0x00000000)],
                ),
              ),
            ),
          ),

          // 设置下拉展开时，点预览区任意位置收起；返回键 / 齿轮 / 下拉面板
          // 在它之上，不会被遮罩截获。
          if (_settingsOpen)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              bottom: sheetHeight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSettings,
                child: const SizedBox.expand(),
              ),
            ),

          Positioned(
            top: 0,
            left: 16,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _IconCircleButton(
                  icon: Icons.arrow_back_ios_new,
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
          ),

          Positioned(
            top: 0,
            right: 16,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _IconCircleButton(
                      icon: Icons.settings,
                      yellowBackground: true,
                      onTap: _toggleSettings,
                    ),
                    if (_supportsFloatingPrompt) ...[
                      const SizedBox(height: 6),
                      IconButton(
                        tooltip: _t(_floatingActive
                            ? 'closeFloatingPrompt'
                            : 'floatingPrompt'),
                        isSelected: _floatingActive,
                        onPressed:
                            _floatingStarting ? null : _toggleFloatingPrompt,
                        icon: const Icon(Icons.picture_in_picture_alt_outlined),
                        selectedIcon: const Icon(Icons.picture_in_picture_alt),
                        color: AppColors.accent,
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xAA000000),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),

          // 录制状态横幅：启动中提示文案；已在录显示红点 + 大号读秒；暂停显示已暂停。
          if (_controller.recordingActive)
            Positioned(
              top: 96,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: _controller.isStarting
                      ? Text(
                          _t('startingVideo'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: _controller.isPaused
                                    ? AppColors.accent
                                    : const Color(0xFFE53935),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              _controller.isPaused
                                  ? '${_t('paused')} ${formatRecordElapsed(_controller.recordElapsed)}'
                                  : '${_t('recording')} ${formatRecordElapsed(_controller.recordElapsed)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),

          // 底部磨砂浮层。
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: sheetHeight,
            child: _PromptSheet(
              controller: _controller,
              currentSentenceKey: _currentSentenceKey,
              fontSize: _settings.fontSize,
              lang: _lang,
              onPrimary: _onPrimary,
              onRecord: _toggleRecord,
              onAudioRecord: _enterAudioMode,
              onTogglePause: _togglePause,
              onBackgroundTap: _closeSettings,
            ),
          ),
        ],
      ),
    );
  }
}

/// 网页预览专用相机占位：用一张客厅实拍感图片当底（assets/preview-bg.jpg），
/// 专门用来验面板透不透——透了就能在面板后看到沙发、植物、窗户，不透就看不到。
/// 只在 kIsWeb 时由 _buildPreview 使用，iOS 不走这里。
class _WebPreviewPlaceholder extends StatelessWidget {
  const _WebPreviewPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          'assets/preview-bg.jpg',
          fit: BoxFit.cover,
        ),
        const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.videocam_outlined,
                color: Colors.white,
                size: 40,
              ),
              SizedBox(height: 12),
              Text(
                '相机预览',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  shadows: [
                    Shadow(
                      color: Colors.black54,
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              SizedBox(height: 6),
              Text(
                '网页预览占位 · 不调用相机',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  shadows: [
                    Shadow(
                      color: Colors.black54,
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PreviewPlaceholder extends StatelessWidget {
  final String lang;
  final String message;

  const _PreviewPlaceholder({required this.lang, required this.message});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.videocam_off_outlined,
              color: Colors.white54,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              AppStrings.text(lang, 'previewUnavailable'),
              style: const TextStyle(color: Colors.white70, fontSize: 15),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 浅色磨砂玻璃容器：50% 白底 + 模糊 + 细白边 + 轻阴影。
/// 齿轮、设置药丸、语言列表和回退按钮共用。
class _LightGlass extends StatelessWidget {
  final double? width;
  final double? height;
  final BorderRadiusGeometry borderRadius;
  final double opacity;
  final Widget child;

  const _LightGlass({
    this.width,
    this.height,
    required this.borderRadius,
    this.opacity = 0.5,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: opacity),
              borderRadius: borderRadius,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 方向光照边线：右上与左下两处白色最亮，其余位置渐隐到透明，
/// 像光打在边上的感觉。
/// 圆环用 SweepGradient：从 3 点钟方向顺时针扫，stops 0.375 = 135°（左下）、
/// 0.875 = 315°（右上）；首尾都是透明，首尾相接不断。
/// 圆角矩形不能用同一个 Sweep：扫掠渐变是按中心角度算的，宽面板上 315°/135°
/// 方向只打到上下边的中段（离中心半个高度处），亮区落在边中段、右上角反而暗，
/// 看着像方向反了；所以矩形改用对角线 LinearGradient（左下→右上），
/// 亮峰正好落在右上、左下两个角上，与宽高比无关，其余两角和中心落在 0.5 处透明。
/// radius 为空画圆环，否则画圆角矩形边线。
class _LightEdgePainter extends CustomPainter {
  final double strokeWidth;
  final BorderRadius? radius;

  const _LightEdgePainter({required this.strokeWidth, this.radius});

  static const _lightGradient = SweepGradient(
    colors: [
      Color.fromRGBO(255, 255, 255, 0),
      Color.fromRGBO(255, 255, 255, 0.35),
      Color.fromRGBO(255, 255, 255, 1),
      Color.fromRGBO(255, 255, 255, 0.35),
      Color.fromRGBO(255, 255, 255, 0),
      Color.fromRGBO(255, 255, 255, 0.35),
      Color.fromRGBO(255, 255, 255, 1),
      Color.fromRGBO(255, 255, 255, 0),
    ],
    stops: [0.0, 0.2, 0.375, 0.55, 0.7, 0.8, 0.875, 1.0],
  );

  // 矩形边线专用：左下（0.0）与右上（1.0）亮峰，其余两角和中心（0.5）透明；
  // 亮峰到 0.35 的衰减距离与圆环版一致。
  static const _cornerLightGradient = LinearGradient(
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
    colors: [
      Color.fromRGBO(255, 255, 255, 1),
      Color.fromRGBO(255, 255, 255, 0.35),
      Color.fromRGBO(255, 255, 255, 0),
      Color.fromRGBO(255, 255, 255, 0),
      Color.fromRGBO(255, 255, 255, 0.35),
      Color.fromRGBO(255, 255, 255, 1),
    ],
    stops: [0.0, 0.175, 0.35, 0.65, 0.825, 1.0],
  );

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (radius == null) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..shader = _lightGradient.createShader(rect);
      canvas.drawCircle(
        rect.center,
        (size.shortestSide - strokeWidth) / 2,
        paint,
      );
    } else {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..shader = _cornerLightGradient.createShader(rect);
      canvas.drawRRect(
        radius!.toRRect(rect.deflate(strokeWidth / 2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LightEdgePainter oldDelegate) =>
      strokeWidth != oldDelegate.strokeWidth || radius != oldDelegate.radius;
}

/// 录像和录音控制面板共用的深灰磨砂底板。
class _DarkGlass extends StatelessWidget {
  final Widget child;

  const _DarkGlass({required this.child});

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.all(Radius.circular(28));
    return DecoratedBox(
      decoration: const BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Color(0x29000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: CustomPaint(
            foregroundPainter: const _LightEdgePainter(
              strokeWidth: 0.8,
              radius: radius,
            ),
            child: DecoratedBox(
              decoration: const BoxDecoration(
                borderRadius: radius,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x702E3038), Color(0x88222630)],
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _IconCircleButton extends StatelessWidget {
  final IconData icon;
  final bool yellowBackground;
  final VoidCallback onTap;

  const _IconCircleButton({
    required this.icon,
    this.yellowBackground = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (yellowBackground) {
      // 黄底实心圆 + 黑图标（右上角齿轮用）。
      return GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: const BoxDecoration(
            color: AppColors.accent,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: const Color(0xFF1C1C1E), size: 20),
        ),
      );
    }
    return GestureDetector(
      onTap: onTap,
      child: _LightGlass(
        width: 44,
        height: 44,
        borderRadius: BorderRadius.circular(22),
        child: Icon(icon, color: const Color(0xFF1C1C1E), size: 20),
      ),
    );
  }
}

/// 下部磨砂浮层：提示词列表、操作按钮和进度条。
class _PromptSheet extends StatelessWidget {
  final SelfiePromptController controller;
  final GlobalKey currentSentenceKey;
  final double fontSize;
  final String lang;
  final VoidCallback onPrimary;
  final VoidCallback onRecord;
  final VoidCallback onAudioRecord;
  final VoidCallback onTogglePause;
  final VoidCallback? onBackgroundTap;

  const _PromptSheet({
    required this.controller,
    required this.currentSentenceKey,
    required this.fontSize,
    required this.lang,
    required this.onPrimary,
    required this.onRecord,
    required this.onAudioRecord,
    required this.onTogglePause,
    this.onBackgroundTap,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: Container(
        // 浮层底色黑 10%：比原来 25% 更透，镜头画面能透出来。
        color: Colors.black.withValues(alpha: 0.10),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                children: [
                  GestureDetector(
                    onTap: onBackgroundTap,
                    onVerticalDragStart: controller.scroll.handleDragStart,
                    onVerticalDragEnd: controller.scroll.handleDragEnd,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        // 上下各留半个视口高，让第一行和最后一行也能居中。
                        final centerPadding = constraints.maxHeight / 2;
                        return SingleChildScrollView(
                          controller: controller.scroll.scrollController,
                          child: PromptSentenceList(
                            model: controller.model,
                            fontSize: fontSize,
                            currentSentenceKey: currentSentenceKey,
                            centerPadding: centerPadding,
                          ),
                        );
                      },
                    ),
                  ),
                  // 固定黄标：钉在提词板正中间左侧，像一把标尺；
                  // 文字滚动经过它，黄标本身不动。
                  IgnorePointer(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 3,
                        height: fontSize * 1.6,
                        color: kAccentYellow,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (controller.recordedPath != null) ...[
              const SizedBox(height: 8),
              Center(
                child: Column(
                  children: [
                    Text(
                      AppStrings.text(lang, 'recordedDuration', {
                        'd': (controller.recordedDuration ?? 0)
                            .toStringAsFixed(1),
                      }),
                      style: const TextStyle(
                        color: Color(0xFF9BE39B),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      AppStrings.text(lang, 'recordedSize', {
                        's': formatFileSize(controller.recordedSizeBytes, lang),
                      }),
                      style: const TextStyle(
                        color: Color(0xFF9BE39B),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      controller.albumSaved
                          ? AppStrings.text(lang, 'albumSavedLabel')
                          : AppStrings.text(lang, 'albumNotSaved', {
                              'e': controller.albumErrorMessage ??
                                  controller.albumErrorCode ??
                                  '',
                            }),
                      style: TextStyle(
                        color: controller.albumSaved
                            ? const Color(0xFF9BE39B)
                            : AppColors.accent,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            // 降级 / 完成模式的小胶囊放在面板内的操作行上方。
            _DarkGlass(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (controller.isFallback || controller.isCompleted) ...[
                      Center(
                        child: _PrimaryPill(
                          controller: controller,
                          onTap: onPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _ToolbarRow(
                      lang: lang,
                      isAudio: false,
                      active: controller.recordingActive,
                      pauseEnabled: controller.isRecording,
                      starting: controller.isStarting,
                      paused: controller.isPaused,
                      elapsed: controller.recordElapsed,
                      onRetake: () {
                        ScaffoldMessenger.of(context).hideCurrentSnackBar();
                        controller.retakeRecording();
                      },
                      onPause: onTogglePause,
                      onRecord: onRecord,
                      onSelectVideo: () {},
                      onSelectAudio: onAudioRecord,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            // 收音条：从右上角移到控制面板下面、水平居中；进度条在它下面。
            Center(
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) =>
                    _LevelMeter(level: controller.micLevel),
              ),
            ),
            const SizedBox(height: 6),
            _ProgressBar(controller: controller),
          ],
        ),
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  final SelfiePromptController controller;

  const _ProgressBar({required this.controller});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: controller.model.progress,
        minHeight: 3,
        backgroundColor: AppColors.surface,
        valueColor: const AlwaysStoppedAnimation(AppColors.accent),
      ),
    );
  }
}

/// 工具栏圆钮：52px 深色半透明圆圈 + 方向光照圈边（右上、左下亮，其余渐隐），照参考图抄。
/// 填充是深灰半透明（白 12% 盖在磨砂上，比面板略亮一档）+ 12 模糊；
/// 圈边是 1px 白 45%；里面是 26px 白色细线条图标；描述字 11px 白色在圆圈下面。
/// 录制钮不用这个（它是 52px 白圈套红圈的同心圆，见 _RecordButton）。
class _CircleButton extends StatelessWidget {
  final Widget icon;

  const _CircleButton({required this.icon});

  @override
  Widget build(BuildContext context) {
    // 方向光照圈边：右上、左下亮，其余渐隐；画在填充上面。
    return CustomPaint(
      foregroundPainter: const _LightEdgePainter(strokeWidth: 1),
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.22),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipOval(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // 暗底（黑 45%），白图标在黄色面板上才看得清。
                color: Colors.black.withValues(alpha: 0.45),
              ),
              child: Center(child: icon),
            ),
          ),
        ),
      ),
    );
  }
}

/// 暂停 glyph：两根纯白细竖条（细线条风格；实心的 Icons.pause 在圈里太沉）。
class _PauseGlyph extends StatelessWidget {
  const _PauseGlyph();

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 6),
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    );
  }
}

/// 继续 glyph：纯白细线三角描边（细线条风格；实心的 Icons.play_arrow 在圈里太沉）。
class _PlayGlyph extends StatelessWidget {
  const _PlayGlyph();

  @override
  Widget build(BuildContext context) {
    return const CustomPaint(
      size: Size(22, 22),
      painter: _TriangleOutlinePainter(),
    );
  }
}

class _TriangleOutlinePainter extends CustomPainter {
  const _TriangleOutlinePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(size.width * 0.28, size.height * 0.16)
      ..lineTo(size.width * 0.28, size.height * 0.84)
      ..lineTo(size.width * 0.84, size.height * 0.5)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 录像和录音共用的底部工具栏。暂停钮始终占位，录制时可用。
class _ToolbarRow extends StatelessWidget {
  final String lang;
  final bool isAudio;
  final bool active;
  final bool pauseEnabled;
  final bool starting;
  final bool paused;
  final Duration elapsed;
  final VoidCallback onRetake;
  final VoidCallback onPause;
  final VoidCallback onRecord;
  final VoidCallback onSelectVideo;
  final VoidCallback onSelectAudio;

  const _ToolbarRow({
    required this.lang,
    required this.isAudio,
    required this.active,
    required this.pauseEnabled,
    required this.starting,
    required this.paused,
    required this.elapsed,
    required this.onRetake,
    required this.onPause,
    required this.onRecord,
    required this.onSelectVideo,
    required this.onSelectAudio,
  });

  @override
  Widget build(BuildContext context) {
    // 左侧放重来 + 暂停（52 + 20 + 52 = 124）；右侧等宽，只放切模式钮（靠右）。
    const sideWidth = 124.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: sideWidth,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ToolbarIconButton(
                label: AppStrings.text(lang, 'retake'),
                icon: const Icon(
                  Icons.refresh,
                  color: Colors.white,
                  size: 26,
                ),
                onTap: onRetake,
              ),
              const SizedBox(width: 20),
              _ToolbarIconButton(
                label: AppStrings.text(lang, paused ? 'resume' : 'pause'),
                icon: paused ? const _PlayGlyph() : const _PauseGlyph(),
                onTap: pauseEnabled ? onPause : null,
              ),
            ],
          ),
        ),
        // 中间：录像钮。录像模式时是红圈，点它录制 / 停止；
        // 录音模式时是正常颜色，点它切回录像。
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: _RecordButton(
              lang: lang,
              modeIcon: Icons.videocam,
              modeLabel: AppStrings.text(lang, 'video'),
              isCurrentMode: !isAudio,
              active: isAudio ? false : active,
              starting: isAudio ? false : starting,
              elapsed: isAudio ? Duration.zero : elapsed,
              onTap: isAudio ? onSelectVideo : onRecord,
            ),
          ),
        ),
        // 右侧：录音钮，只一个。录音模式时是红圈，点它录制 / 停止；
        // 录像模式时是正常颜色，点它切到录音。位置永远在右、不动。
        SizedBox(
          width: sideWidth,
          child: Align(
            alignment: Alignment.topRight,
            child: _RecordButton(
              lang: lang,
              modeIcon: Icons.mic,
              modeLabel: AppStrings.text(lang, 'audioRecord'),
              isCurrentMode: isAudio,
              active: isAudio ? active : false,
              starting: isAudio ? starting : false,
              elapsed: isAudio ? elapsed : Duration.zero,
              onTap: isAudio ? onRecord : onSelectAudio,
            ),
          ),
        ),
      ],
    );
  }
}

/// 工具栏小钮：26px 图标套在 52px 圆圈里（方向光照圈边），
/// 下方使用 11px 白色说明文字。
class _ToolbarIconButton extends StatelessWidget {
  final String label;
  final Widget icon;
  final VoidCallback? onTap;

  const _ToolbarIconButton({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 52,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Opacity(
              opacity: onTap == null ? 0.35 : 1.0,
              child: _CircleButton(icon: icon),
            ),
            const SizedBox(height: 5),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 模式录制钮：录像 / 录音各一个，各待原位、永不换位。
/// 当前模式的钮是红圈（38px 红实心圆 + 白图标，没录时白图标、在录/启动中白方块），
/// 点它就是录制 / 停止；另一个模式的钮是正常颜色（暗底圆 + 白图标），
/// 下方白字在录制时显示计时，启动时显示启动状态，
/// 平时显示模式名（录像 / 录音）。
class _RecordButton extends StatelessWidget {
  final String lang;
  final IconData modeIcon;
  final String modeLabel;
  final bool isCurrentMode;
  final bool active;
  final bool starting;
  final Duration elapsed;
  final VoidCallback onTap;

  const _RecordButton({
    required this.lang,
    required this.modeIcon,
    required this.modeLabel,
    required this.isCurrentMode,
    required this.active,
    required this.starting,
    required this.elapsed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final label = !active
        ? modeLabel
        : starting
            ? AppStrings.text(lang, 'starting')
            : formatRecordElapsed(elapsed);
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 52,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isCurrentMode)
              // 红圈：方向光照外圈（右上、左下亮）+ 红实心圆。
              CustomPaint(
                foregroundPainter: const _LightEdgePainter(strokeWidth: 2),
                child: Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.25),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  // 内圈红色实心圆（38px，与白环之间留约 5px 间隙透出面板底）；
                  // 没录时红圆中央是白色模式图标；录制中 / 启动中红圆中央画白色方块（停止指示）。
                  child: Center(
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.danger,
                      ),
                      child: active
                          ? Center(
                              child: Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                            )
                          : Center(
                              child: Icon(
                                modeIcon,
                                color: Colors.white,
                                size: 20,
                              ),
                            ),
                    ),
                  ),
                ),
              )
            else
              // 正常颜色：暗底圆 + 白图标（和重来 / 暂停同款）。
              _CircleButton(
                icon: Icon(modeIcon, color: Colors.white, size: 26),
              ),
            const SizedBox(height: 5),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 左侧小胶囊：仅降级 / 完成模式出现，承担「手动下一句 / 再读一遍」；语音监听随录像联动。
class _PrimaryPill extends StatelessWidget {
  final SelfiePromptController controller;
  final VoidCallback onTap;

  const _PrimaryPill({required this.controller, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: AppColors.accent,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              controller.isCompleted ? Icons.replay : Icons.touch_app,
              color: const Color(0xFF1C1C1E),
              size: 20,
            ),
            const SizedBox(width: 8),
            Text(
              controller.primaryButtonLabel,
              style: const TextStyle(
                  color: Color(0xFF1C1C1E), fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

/// 齿轮下拉：点齿轮后，设置标签一个个从齿轮下面逐个掉下来（依次出现动画），
/// 每个标签是独立的浅色磨砂玻璃药丸（不是一整块面板）。
/// 顺序：字号（最宽，里面是滑轨）、镜像、自动滚动、翻转镜头、语言。
class _SettingsDropdown extends StatefulWidget {
  final AppSettings settings;
  final String lang;
  final bool isRearCamera;
  final bool languageOpen;

  /// 是否显示相机项（镜像、翻转镜头）：录像页 true；录音页没有镜头画面，传 false 隐藏这两颗。
  final bool showCameraItems;
  final ValueChanged<double> onFontSize;
  final VoidCallback onToggleMirror;
  final VoidCallback onToggleAutoScroll;
  final VoidCallback onToggleCamera;
  final VoidCallback onToggleLanguageList;
  final ValueChanged<String> onLanguage;

  const _SettingsDropdown({
    required this.settings,
    required this.lang,
    required this.isRearCamera,
    required this.languageOpen,
    this.showCameraItems = true,
    required this.onFontSize,
    required this.onToggleMirror,
    required this.onToggleAutoScroll,
    required this.onToggleCamera,
    required this.onToggleLanguageList,
    required this.onLanguage,
  });

  @override
  State<_SettingsDropdown> createState() => _SettingsDropdownState();
}

class _SettingsDropdownState extends State<_SettingsDropdown>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 550),
    )..forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// 第 index 颗药丸的出现进度（0..1），依次错开掉下。
  double _stagger(int index) {
    final start = index * 0.12;
    final v = ((_ctrl.value - start) / 0.55).clamp(0.0, 1.0);
    return Curves.easeOut.transform(v);
  }

  Widget _dropIn({required int index, required Widget child}) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final t = _stagger(index);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, -12 * (1 - t)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    String t(String key) => AppStrings.text(widget.lang, key);
    // 按可见项依次排药丸（录音页隐藏镜像和翻转镜头两颗），掉下动画按可见顺序依次错开。
    final pills = <Widget>[];
    // 字号药丸（最宽 252，里面是滑轨 14–34、步进 2、默认 24）。
    pills.add(
      _LightGlass(
        width: 252,
        height: 50,
        borderRadius: BorderRadius.circular(25),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Text(
                t('fontSize'),
                style: const TextStyle(
                  color: Color(0xFF1C1C1E),
                  fontSize: 14,
                ),
              ),
              Expanded(
                child: Slider(
                  value: s.fontSize.clamp(14.0, 34.0).toDouble(),
                  min: 14,
                  max: 34,
                  divisions: 10,
                  activeColor: AppColors.accent,
                  inactiveColor: Colors.black.withValues(alpha: 0.18),
                  thumbColor: Colors.white,
                  onChanged: widget.onFontSize,
                ),
              ),
              SizedBox(
                width: 24,
                child: Text(
                  s.fontSize.toInt().toString(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFF1C1C1E),
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // 镜像（仅录像页）。
    if (widget.showCameraItems) {
      pills.add(
        _SettingsPill(
          label: t('mirror'),
          child: _MiniSwitch(
            value: s.mirror,
            onChanged: (_) => widget.onToggleMirror(),
          ),
        ),
      );
    }
    // 自动滚动。
    pills.add(
      _SettingsPill(
        label: t('autoScroll'),
        child: _MiniSwitch(
          value: s.autoScroll,
          onChanged: (_) => widget.onToggleAutoScroll(),
        ),
      ),
    );
    // 翻转镜头（仅录像页）：胶囊开关，开＝后置、关＝前置，默认前置。
    if (widget.showCameraItems) {
      pills.add(
        _SettingsPill(
          label: t('flipCamera'),
          child: _MiniSwitch(
            value: widget.isRearCamera,
            onChanged: (_) => widget.onToggleCamera(),
          ),
        ),
      );
    }
    // 语言。
    pills.add(
      _SettingsPill(
        label: t('language'),
        onTap: widget.onToggleLanguageList,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              s.language == AppStrings.systemCode
                  ? t('followSystem')
                  : AppStrings.languageOptions[s.language] ?? s.language,
              style: const TextStyle(
                color: Color(0xB31C1C1E),
                fontSize: 13,
              ),
            ),
            Icon(
              widget.languageOpen
                  ? Icons.keyboard_arrow_up
                  : Icons.keyboard_arrow_down,
              color: const Color(0x991C1C1E),
              size: 18,
            ),
          ],
        ),
      ),
    );
    // 语言列表（三列，盖在提词上面）。
    // 实心白底：宫格下半截落在提词板区域内，半透明磨砂会让提词白字透出来、
    // 看着像被提词板压住；改实心白底后宫格就是一张浮在提词板上面的白卡。
    // 外层 GestureDetector 吸住宫格内的点按（格间缝隙/边距）：没有它时，
    // 点到缝隙会落到提词板的 onBackgroundTap 上、把下拉收起，看着像“点不到”。
    if (widget.languageOpen) {
      pills.add(
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: _LightGlass(
            width: 252,
            borderRadius: BorderRadius.circular(20),
            opacity: 1.0,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate:
                    const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  childAspectRatio: 2.1,
                ),
                itemCount: AppStrings.languageOptions.length,
                itemBuilder: (context, i) {
                  final entry =
                      AppStrings.languageOptions.entries.elementAt(i);
                  final selected = s.language == entry.key;
                  return GestureDetector(
                    onTap: () => widget.onLanguage(entry.key),
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: selected
                            ? AppColors.accent.withValues(alpha: 0.28)
                            : Colors.black.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(17),
                        border: Border.all(
                          color: selected
                              ? AppColors.accent
                              : Colors.black.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Text(
                        entry.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: const Color(0xFF1C1C1E),
                          fontSize: 12,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
    }
    final children = <Widget>[];
    for (var i = 0; i < pills.length; i++) {
      if (i > 0) children.add(const SizedBox(height: 8));
      children.add(_dropIn(index: i, child: pills[i]));
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: children,
    );
  }
}

/// 齿轮下拉里的设置药丸：统一 160 宽、靠右对齐，字贴左、开关 / 数值贴右。
class _SettingsPill extends StatelessWidget {
  final String label;
  final Widget child;
  final VoidCallback? onTap;

  const _SettingsPill({
    required this.label,
    required this.child,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pill = _LightGlass(
      width: 160,
      height: 44,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Color(0xFF1C1C1E),
                fontSize: 14,
              ),
            ),
            child,
          ],
        ),
      ),
    );
    if (onTap == null) return pill;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: pill,
    );
  }
}

/// 浅底上的小开关：琥珀轨道 + 白钮；关时轨道为浅灰。
class _MiniSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _MiniSwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Switch(
      value: value,
      onChanged: onChanged,
      activeColor: Colors.white,
      activeTrackColor: AppColors.accent,
      inactiveThumbColor: Colors.white,
      inactiveTrackColor: Colors.black.withValues(alpha: 0.18),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

/// 右上角分段电平条：16 根等高竖条，按电平从左往右点亮绿色，其余灰色；不做连续渐变。
class _LevelMeter extends StatelessWidget {
  final double level;

  const _LevelMeter({required this.level});

  static const int barCount = 16;

  @override
  Widget build(BuildContext context) {
    final lit = (level * barCount).round().clamp(0, barCount);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(barCount, (i) {
          final on = i < lit;
          return Container(
            width: 4,
            height: 14,
            margin: EdgeInsets.only(right: i == barCount - 1 ? 0 : 2),
            decoration: BoxDecoration(
              color: on ? const Color(0xFF34C759) : const Color(0xFF5A5A5A),
              borderRadius: BorderRadius.circular(2),
            ),
          );
        }),
      ),
    );
  }
}
