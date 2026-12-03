import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../capture/record_format.dart';
import '../coordinator/selfie_prompt_controller.dart';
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
  late final SelfiePromptController _controller;
  final _currentSentenceKey = GlobalKey();
  int _lastScrolledSentence = 0;
  String? _shownErrorKey;
  String? _previewError;
  String? _initError;
  bool _firstFrameLogged = false;
  Timer? _uiRefreshTimer;

  /// 齿轮下拉面板是否展开；语言子列表是否展开。
  bool _settingsOpen = false;
  bool _languageOpen = false;

  AppSettings get _settings => widget.library.settings;

  /// 当前界面文案语言码（设置跟随系统时按设备语言解析）。
  String get _lang => AppStrings.resolve(_settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  void _toggleSettings() {
    setState(() {
      _settingsOpen = !_settingsOpen;
      if (!_settingsOpen) _languageOpen = false;
    });
  }

  void _closeSettings() {
    if (!_settingsOpen && !_languageOpen) return;
    setState(() {
      _settingsOpen = false;
      _languageOpen = false;
    });
  }

  Widget _buildSettingsDropdown() {
    return _SettingsDropdown(
      settings: _settings,
      lang: _lang,
      isRearCamera: _controller.isRearCamera,
      languageOpen: _languageOpen,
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
    _uiRefreshTimer?.cancel();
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _showErrorIfNeeded();
      _syncPreviewError();
      if (!_settings.autoScroll || _controller.scroll.autoScrollPaused) return;
      final sentence = _controller.model.currentSegmentIndex;
      if (sentence == _lastScrolledSentence) return;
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
      return '${_controller.lastError?.message}（${_controller.lastError?.code}）\n尝试过的候选：$candidates';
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
    try {
      await File(path).delete();
    } catch (_) {
      // 文件已不在了也算删完。
    }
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
          final size = formatFileSize(video.fileSizeBytes);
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
          : NativeCaptureException('channel_error', '录像操作异常：${e.runtimeType}');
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
          final size = formatFileSize(audio.fileSizeBytes);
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
          : NativeCaptureException('channel_error', '录音操作异常：${e.runtimeType}');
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
    if (mounted) setState(() {});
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
          SafeArea(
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
                      ListenableBuilder(
                        listenable: _controller,
                        builder: (context, _) =>
                            _LevelMeter(level: _controller.micLevel),
                      ),
                      const SizedBox(width: 8),
                      _IconCircleButton(
                        icon: Icons.settings,
                        onTap: _toggleSettings,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: GestureDetector(
                      onTap: _closeSettings,
                      onVerticalDragStart: _controller.scroll.handleDragStart,
                      onVerticalDragEnd: _controller.scroll.handleDragEnd,
                      child: SingleChildScrollView(
                        controller: _controller.scroll.scrollController,
                        child: PromptSentenceList(
                          model: _controller.model,
                          fontSize: fontSize,
                          currentSentenceKey: _currentSentenceKey,
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          _PanelRoundButton(
                            label: _t('retake'),
                            icon: Icons.restart_alt,
                            onTap: _restartPrompt,
                          ),
                          Expanded(
                            child: Center(
                              child: SizedBox(
                                width: 190,
                                height: 84,
                                child: Stack(
                                  children: [
                                    Align(
                                      alignment: Alignment.topCenter,
                                      child: _PanelRecordButton(
                                        lang: _lang,
                                        isAudio: true,
                                        active: _controller.isAudioStarting ||
                                            _controller.isAudioRecording,
                                        starting:
                                            _controller.isAudioStarting,
                                        paused: _controller.isAudioPaused,
                                        elapsed:
                                            _controller.audioRecordElapsed,
                                        onTap: _toggleAudioRecord,
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      top: 9,
                                      child: AnimatedOpacity(
                                        opacity: _controller.isAudioRecording
                                            ? 1
                                            : 0,
                                        duration: const Duration(
                                            milliseconds: 200),
                                        child: IgnorePointer(
                                          ignoring:
                                              !_controller.isAudioRecording,
                                          child: _PanelRoundButton(
                                            label: _t(_controller.isAudioPaused
                                                ? 'resume'
                                                : 'pause'),
                                            icon: _controller.isAudioPaused
                                                ? Icons.play_arrow
                                                : Icons.pause,
                                            onTap: _toggleAudioPause,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          _PanelRoundButton(
                            label: _t('video'),
                            icon: Icons.videocam,
                            onTap: _exitAudioMode,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _controller.isAudioStarting
                            ? _t('startingAudio')
                            : _controller.isAudioRecording
                                ? _t('audioStopHint')
                                : _t('audioStartHint'),
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_settingsOpen)
            Positioned(
              top: 64,
              right: 16,
              child: _buildSettingsDropdown(),
            ),
        ],
      ),
    );
  }

  Widget _buildPreview() {
    // 平台预览失败时展示可见兜底占位（含失败原因），避免白屏 / 黑屏。
    if (_previewError != null) {
      return _PreviewPlaceholder(message: _previewError!);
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
        body: _PreviewPlaceholder(message: '提词页初始化失败：$_initError'),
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
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    ListenableBuilder(
                      listenable: _controller,
                      builder: (context, _) =>
                          _LevelMeter(level: _controller.micLevel),
                    ),
                    const SizedBox(height: 8),
                    _IconCircleButton(
                      icon: Icons.settings,
                      onTap: _toggleSettings,
                    ),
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
                                    ? const Color(0xFFFFD60A)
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

          if (_settingsOpen)
            Positioned(
              top: 104,
              right: 16,
              child: _buildSettingsDropdown(),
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

class _PreviewPlaceholder extends StatelessWidget {
  final String message;

  const _PreviewPlaceholder({required this.message});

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
            const Text(
              '预览不可用',
              style: TextStyle(color: Colors.white70, fontSize: 15),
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

class _IconCircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _IconCircleButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.4),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 20),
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
        color: Colors.black.withValues(alpha: 0.25),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: GestureDetector(
                onTap: onBackgroundTap,
                onVerticalDragStart: controller.scroll.handleDragStart,
                onVerticalDragEnd: controller.scroll.handleDragEnd,
                child: SingleChildScrollView(
                  controller: controller.scroll.scrollController,
                  child: PromptSentenceList(
                    model: controller.model,
                    fontSize: fontSize,
                    currentSentenceKey: currentSentenceKey,
                  ),
                ),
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
                        's': formatFileSize(controller.recordedSizeBytes),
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
                            : const Color(0xFFFFC66D),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            // 底部操作面板：整块磨砂（模糊 + 半透明深色底、圆角 24、
            // 细白边、轻阴影），只这一块是新面板，上面排版不动。
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.25),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: _ActionRow(
                      controller: controller,
                      lang: lang,
                      onPrimary: onPrimary,
                      onRecord: onRecord,
                      onAudioRecord: onAudioRecord,
                      onTogglePause: onTogglePause,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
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

class _ActionRow extends StatelessWidget {
  final SelfiePromptController controller;
  final String lang;
  final VoidCallback onPrimary;
  final VoidCallback onRecord;
  final VoidCallback onAudioRecord;
  final VoidCallback onTogglePause;

  const _ActionRow({
    required this.controller,
    required this.lang,
    required this.onPrimary,
    required this.onRecord,
    required this.onAudioRecord,
    required this.onTogglePause,
  });

  @override
  Widget build(BuildContext context) {
    final showPrimary = controller.isFallback || controller.isCompleted;
    // 左列宽度随是否出现降级 / 完成小按钮变化；右侧等宽占位，保证中间录像按钮视觉正中。
    final leftWidth = showPrimary ? 196.0 : 64.0;
    return Row(
      children: [
        SizedBox(
          width: leftWidth,
          child: Row(
            children: [
              _PanelRoundButton(
                label: AppStrings.text(lang, 'retake'),
                icon: Icons.refresh,
                onTap: () {
                  ScaffoldMessenger.of(context).hideCurrentSnackBar();
                  controller.retakeRecording();
                },
              ),
              if (showPrimary) ...[
                const SizedBox(width: 12),
                _PrimaryPill(controller: controller, onTap: onPrimary),
              ],
            ],
          ),
        ),
        Expanded(
          child: Center(
            child: SizedBox(
              width: 190,
              height: 84,
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.topCenter,
                    child: _PanelRecordButton(
                      lang: lang,
                      isAudio: false,
                      active: controller.recordingActive,
                      starting: controller.isStarting,
                      paused: controller.isPaused,
                      elapsed: controller.recordElapsed,
                      onTap: onRecord,
                    ),
                  ),
                  // 暂停键只在录制中出现，紧贴录制钮左侧；录制钮钉在正中央不动。
                  Positioned(
                    left: 0,
                    top: 9,
                    child: AnimatedOpacity(
                      opacity: controller.isRecording ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: !controller.isRecording,
                        child: _PanelRoundButton(
                          label: AppStrings.text(
                            lang,
                            controller.isPaused ? 'resume' : 'pause',
                          ),
                          icon: controller.isPaused
                              ? Icons.play_arrow
                              : Icons.pause,
                          onTap: onTogglePause,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(
          width: leftWidth,
          child: Align(
            alignment: Alignment.centerRight,
            child: _PanelRoundButton(
              label: AppStrings.text(lang, 'audioRecord'),
              icon: Icons.mic,
              onTap: onAudioRecord,
            ),
          ),
        ),
      ],
    );
  }
}

/// 面板里的小钮：50px 圆 + 下面一行描述字。
class _PanelRoundButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  const _PanelRoundButton({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.13),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.24),
              ),
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.85),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

/// 面板里的录制钮：64px 红色渐变圆居中，里面放 ■ + 计时，
/// 下面一行描述字（开始录像 / 录制中 / 已暂停 / 启动中）。
class _PanelRecordButton extends StatelessWidget {
  final String lang;
  final bool isAudio;
  final bool active;
  final bool starting;
  final bool paused;
  final Duration elapsed;
  final VoidCallback onTap;

  const _PanelRecordButton({
    required this.lang,
    required this.isAudio,
    required this.active,
    required this.starting,
    required this.paused,
    required this.elapsed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final label = !active
        ? AppStrings.text(
            lang, isAudio ? 'startAudioRecording' : 'startRecording')
        : starting
            ? AppStrings.text(lang, 'starting')
            : paused
                ? AppStrings.text(lang, 'paused')
                : AppStrings.text(
                    lang, isAudio ? 'audioRecording' : 'recording');
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: active
                  ? const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFFF4D6A), Color(0xFFFF2D55)],
                    )
                  : null,
              color: active
                  ? null
                  : AppColors.danger.withValues(alpha: 0.25),
              border: active
                  ? Border.all(
                      color: Colors.white.withValues(alpha: 0.92),
                      width: 2.5,
                    )
                  : Border.all(color: AppColors.danger, width: 2),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: const Color(0xFFFF2D55).withValues(alpha: 0.25),
                        spreadRadius: 4,
                      ),
                      const BoxShadow(
                        color: Colors.black26,
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  active
                      ? Icons.stop
                      : (isAudio ? Icons.mic : Icons.videocam),
                  color: Colors.white,
                  size: 22,
                ),
                if (active) ...[
                  const SizedBox(height: 2),
                  Text(
                    formatRecordElapsed(elapsed),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              color: paused
                  ? const Color(0xFFFFD60A)
                  : Colors.white.withValues(alpha: 0.85),
              fontSize: 11,
            ),
          ),
        ],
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
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 8),
            Text(
              controller.primaryButtonLabel,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

/// 齿轮下拉面板：提示词字号、镜像、自动滚动、翻转镜头、语言；磨砂底。
class _SettingsDropdown extends StatelessWidget {
  final AppSettings settings;
  final String lang;
  final bool isRearCamera;
  final bool languageOpen;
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
    required this.onFontSize,
    required this.onToggleMirror,
    required this.onToggleAutoScroll,
    required this.onToggleCamera,
    required this.onToggleLanguageList,
    required this.onLanguage,
  });

  @override
  Widget build(BuildContext context) {
    String t(String key) => AppStrings.text(lang, key);
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          width: 268,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DropdownRow(
                label: t('fontSize'),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _StepButton(
                      icon: Icons.remove,
                      onTap: () => onFontSize(
                        (settings.fontSize - 2).clamp(14.0, 26.0),
                      ),
                    ),
                    SizedBox(
                      width: 30,
                      child: Text(
                        settings.fontSize.toInt().toString(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    _StepButton(
                      icon: Icons.add,
                      onTap: () => onFontSize(
                        (settings.fontSize + 2).clamp(14.0, 26.0),
                      ),
                    ),
                  ],
                ),
              ),
              const _DropdownDivider(),
              _DropdownRow(
                label: t('mirror'),
                child: _MiniSwitch(
                  value: settings.mirror,
                  onChanged: (_) => onToggleMirror(),
                ),
              ),
              const _DropdownDivider(),
              _DropdownRow(
                label: t('autoScroll'),
                child: _MiniSwitch(
                  value: settings.autoScroll,
                  onChanged: (_) => onToggleAutoScroll(),
                ),
              ),
              const _DropdownDivider(),
              _DropdownRow(
                label: t('flipCamera'),
                onTap: onToggleCamera,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isRearCamera ? t('rearCamera') : t('frontCamera'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.cameraswitch,
                      color: Colors.white70,
                      size: 18,
                    ),
                  ],
                ),
              ),
              const _DropdownDivider(),
              _DropdownRow(
                label: t('language'),
                onTap: onToggleLanguageList,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      settings.language == AppStrings.systemCode
                          ? t('followSystem')
                          : AppStrings.languageOptions[settings.language] ??
                              settings.language,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                    Icon(
                      languageOpen
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      color: Colors.white70,
                      size: 18,
                    ),
                  ],
                ),
              ),
              if (languageOpen) ...[
                const _DropdownDivider(),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: AppStrings.languageOptions.entries.map((entry) {
                        final selected = settings.language == entry.key;
                        return GestureDetector(
                          onTap: () => onLanguage(entry.key),
                          behavior: HitTestBehavior.opaque,
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    entry.value,
                                    style: TextStyle(
                                      color: selected
                                          ? const Color(0xFFFFD60A)
                                          : Colors.white,
                                      fontSize: 14,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                                if (selected)
                                  const Icon(
                                    Icons.check,
                                    color: Color(0xFFFFD60A),
                                    size: 18,
                                  ),
                              ],
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DropdownRow extends StatelessWidget {
  final String label;
  final Widget child;
  final VoidCallback? onTap;

  const _DropdownRow({
    required this.label,
    required this.child,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
          child,
        ],
      ),
    );
    if (onTap == null) return row;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: row,
    );
  }
}

class _DropdownDivider extends StatelessWidget {
  const _DropdownDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      color: Colors.white.withValues(alpha: 0.12),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _StepButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
        ),
        child: Icon(icon, color: Colors.white, size: 16),
      ),
    );
  }
}

class _MiniSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _MiniSwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Switch(
      value: value,
      onChanged: onChanged,
      activeColor: const Color(0xFFFFD60A),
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
