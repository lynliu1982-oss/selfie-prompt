import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../pip/prompt_pip_service.dart';
import '../capture/record_format.dart';
import '../coordinator/selfie_prompt_controller.dart';
import '../data/prompt_library.dart';
import '../data/saved_recordings.dart';
import '../diag/diag_log.dart';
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
  final _pipService = PromptPipService();
  bool _pipActive = false;
  StreamSubscription<String>? _pipSub;

  AppSettings get _settings => widget.library.settings;

  @override
  void initState() {
    super.initState();
    DiagLog.instance.log('runner_pushed', {'itemId': widget.item.id});
    DiagLog.instance.log('runner_page_open', {'itemId': widget.item.id});
    _controller = SelfiePromptController(promptText: widget.item.text);
    _controller.addListener(_onControllerChanged);
    try {
      _controller.setup();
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
    // 悬浮画中画状态：进页同步一次原生态；原生侧关闭 / 失败时回推刷新。
    _pipSub = _pipService.stateChanges.listen((state) {
      if (!mounted) return;
      if (state == 'started') {
        setState(() => _pipActive = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('悬浮提词已弹出，直接切到抖音或视频号，小窗会浮在上面；再点右上角“悬浮”可关闭'),
            duration: Duration(seconds: 4),
          ),
        );
      } else if (state == 'stopped') {
        setState(() => _pipActive = false);
      } else if (state.startsWith('error:')) {
        setState(() => _pipActive = false);
        final message = state.substring('error:'.length);
        // 画中画报错时把原文记进诊断日志（App 的 Documents 目录 diag.log，
        // “文件”App 里能看到），方便把报错原样发给助手定位。
        DiagLog.instance.log('pip_error', {'message': message});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    });
    _pipService.isPipActive().then((active) {
      if (mounted && active != _pipActive) setState(() => _pipActive = active);
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _uiRefreshTimer?.cancel();
    _pipSub?.cancel();
    _pipService.dispose();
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
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('保存'),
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
        const SnackBar(content: Text('正在录音，请先停止录音再录像')),
      );
      return;
    }
    // 启动中再点不是取消，只是还没起起来：提示等一下，不打断启动。
    if (_controller.isStarting) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在启动录像，请稍候')),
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
            title: '保存这次录像吗？',
            content:
                '时长 ${video.duration.toStringAsFixed(1)} 秒，$size。\n保存后存入相册，也会出现在首页“已保存”里；取消则不保留。',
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
                        ? '视频已保存，可在首页“已保存”里查看，也已存入相册'
                        : '视频已保存到“已保存”，但相册未保存：${album.errorMessage ?? album.errorCode ?? ''}',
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
              const SnackBar(content: Text('已取消保存，视频未保留')),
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
        const SnackBar(content: Text('正在录像，请先停止录像再录音')),
      );
      return;
    }
    // 点“开始录音”后正在启动时，再点红色按钮不是取消：提示等一下，
    // 否则启动会被打断，看起来就像“要点两次才开始录”。
    if (_controller.isAudioStarting) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在启动录音，请稍候')),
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
            title: '保存这次录音吗？',
            content:
                '时长 ${audio.duration.toStringAsFixed(1)} 秒，$size。\n保存后会出现在首页“已保存”里，也可在“文件”App 里找到；取消则不保留。',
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
              const SnackBar(
                content: Text('音频已保存，可在首页“已保存”里查看，也可在“文件”App 里找到'),
              ),
            );
          } else {
            await _deleteFile(audio.path);
            _controller.clearLastRecordingResult();
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('已取消保存，音频未保留')),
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
        const SnackBar(content: Text('正在启动录音，请稍候')),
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
      const SnackBar(content: Text('已回到开头，可以重新开始录')),
    );
  }

  /// 切到录音页：只切换页面，不自动开录；到了录音页点录音才开始录。
  void _enterAudioMode() {
    if (_controller.recordingActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在录像，请先停止录像再切到录音')),
      );
      return;
    }
    _controller.enterAudioMode();
  }

  /// 切回录像页：只切换页面；正在录音时先拦住。
  void _exitAudioMode() {
    if (_controller.isAudioStarting || _controller.isAudioRecording) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在录音，请先停止录音再切到录像')),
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
        const SnackBar(content: Text('录制中不能切换镜头，请先停止')),
      );
      return;
    }
    try {
      await _controller.switchCamera(mirror: _settings.mirror);
    } on NativeCaptureException catch (e) {
      _showError(e);
    }
  }

  Future<void> _togglePip() async {
    try {
      if (_pipActive) {
        await _pipService.stopPip();
        if (mounted) setState(() => _pipActive = false);
      } else {
        final fontSize = (_settings.fontSize * 1.5).clamp(30.0, 54.0);
        // 只发启动请求；小窗真正弹出来后原生侧会回推 started，那时再亮状态、弹提示。
        // 点完“悬浮”不用按 Home 键，失败了也会直接报原因，不会先报个假成功。
        await _pipService.startPip(
          text: widget.item.text,
          fontSize: fontSize,
          speed: 14,
        );
      }
    } on NativeCaptureException catch (e) {
      _showError(e);
    }
  }

  Future<void> _updateSettings(AppSettings settings) async {
    await widget.library.updateSettings(settings);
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
      body: SafeArea(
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
                              ? '正在启动录音…'
                              : _controller.isAudioRecording
                                  ? '录音中 ${formatRecordElapsed(_controller.audioRecordElapsed)}'
                                  : '录音 · 未开始',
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
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: GestureDetector(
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
                      GestureDetector(
                        onTap: _restartPrompt,
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.restart_alt,
                                  color: Colors.white, size: 22),
                              SizedBox(height: 4),
                              Text(
                                '重来',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Center(
                          child: GestureDetector(
                            onTap: _toggleAudioRecord,
                            child: Container(
                              width: 72,
                              height: 72,
                              decoration: const BoxDecoration(
                                color: AppColors.danger,
                                shape: BoxShape.circle,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    _controller.isAudioRecording ||
                                            _controller.isAudioStarting
                                        ? Icons.stop
                                        : Icons.mic,
                                    color: Colors.white,
                                    size: 24,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _controller.isAudioRecording
                                        ? formatRecordElapsed(
                                            _controller.audioRecordElapsed)
                                        : _controller.isAudioStarting
                                            ? '启动中'
                                            : '开始录音',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _exitAudioMode,
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.videocam,
                                  color: Colors.white, size: 22),
                              SizedBox(height: 4),
                              Text(
                                '录像',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _controller.isAudioStarting
                        ? '正在启动录音…'
                        : _controller.isAudioRecording
                            ? '录音中，点红色按钮停止'
                            : '点红色按钮开始录音',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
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
                    PopupMenuButton<double>(
                      tooltip: '提示词字号',
                      initialValue: _settings.fontSize,
                      onSelected: (size) =>
                          _updateSettings(_settings.copyWith(fontSize: size)),
                      itemBuilder: (context) => [
                        for (final size in const [
                          14.0,
                          16.0,
                          18.0,
                          20.0,
                          22.0,
                          24.0,
                          26.0,
                        ])
                          PopupMenuItem(
                            value: size,
                            child: Text('${size.toInt()}'),
                          ),
                      ],
                      child: const _ControlLabel(label: '提示词字号'),
                    ),
                    _ControlLabel(
                      label: '镜像',
                      selected: _settings.mirror,
                      onTap: _toggleMirror,
                    ),
                    _ControlLabel(
                      label: '自动滚动',
                      selected: _settings.autoScroll,
                      onTap: () => _updateSettings(
                        _settings.copyWith(autoScroll: !_settings.autoScroll),
                      ),
                    ),
                    _ControlLabel(
                      label: _controller.isRearCamera ? '后置镜头' : '翻转镜头',
                      selected: _controller.isRearCamera,
                      onTap: _toggleCamera,
                    ),
                    _ControlLabel(
                      label: '悬浮',
                      selected: _pipActive,
                      onTap: _togglePip,
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 录制状态横幅：启动中提示文案；已在录显示红点 + 大号读秒。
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
                      ? const Text(
                          '正在启动录制…',
                          style: TextStyle(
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
                              decoration: const BoxDecoration(
                                color: Color(0xFFE53935),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              '录制中 ${formatRecordElapsed(_controller.recordElapsed)}',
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
              onPrimary: _onPrimary,
              onRecord: _toggleRecord,
              onAudioRecord: _enterAudioMode,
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
  final VoidCallback onPrimary;
  final VoidCallback onRecord;
  final VoidCallback onAudioRecord;

  const _PromptSheet({
    required this.controller,
    required this.currentSentenceKey,
    required this.fontSize,
    required this.onPrimary,
    required this.onRecord,
    required this.onAudioRecord,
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
                      '已录时长 ${(controller.recordedDuration ?? 0).toStringAsFixed(1)} 秒',
                      style: const TextStyle(
                        color: Color(0xFF9BE39B),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '文件大小 ${formatFileSize(controller.recordedSizeBytes)}',
                      style: const TextStyle(
                        color: Color(0xFF9BE39B),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      controller.albumSaved
                          ? '已存入相册'
                          : '相册未存：${controller.albumErrorMessage ?? controller.albumErrorCode ?? '未知原因'}',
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
            _ActionRow(
              controller: controller,
              onPrimary: onPrimary,
              onRecord: onRecord,
              onAudioRecord: onAudioRecord,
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
  final VoidCallback onPrimary;
  final VoidCallback onRecord;
  final VoidCallback onAudioRecord;

  const _ActionRow({
    required this.controller,
    required this.onPrimary,
    required this.onRecord,
    required this.onAudioRecord,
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
              _RoundButton(
                label: '重来',
                icon: Icons.refresh,
                backgroundColor: AppColors.surface,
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
            child: _RecordButton(
              active: controller.recordingActive,
              starting: controller.isStarting,
              elapsed: controller.recordElapsed,
              onTap: onRecord,
            ),
          ),
        ),
        SizedBox(
          width: leftWidth,
          child: Align(
            alignment: Alignment.centerRight,
            child: _RoundButton(
              label: '录音',
              icon: Icons.mic,
              backgroundColor: AppColors.surface,
              onTap: onAudioRecord,
            ),
          ),
        ),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color backgroundColor;
  final VoidCallback onTap;

  const _RoundButton({
    required this.label,
    required this.icon,
    required this.backgroundColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: backgroundColor,
          shape: BoxShape.circle,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 12),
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

/// 录像按钮：按下瞬间即切停止态（红底白色方点）；启动中显示「启动中」，录制中显示计时。
class _RecordButton extends StatelessWidget {
  final bool active;
  final bool starting;
  final Duration elapsed;
  final VoidCallback onTap;

  const _RecordButton({
    required this.active,
    required this.starting,
    required this.elapsed,
    required this.onTap,
  });

  String get _timerText => formatRecordElapsed(elapsed);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          color: active
              ? AppColors.danger
              : AppColors.danger.withValues(alpha: 0.25),
          shape: BoxShape.circle,
          border: active ? null : Border.all(color: AppColors.danger, width: 2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              active ? Icons.stop : Icons.videocam,
              color: Colors.white,
              size: 24,
            ),
            const SizedBox(height: 4),
            Text(
              active ? (starting ? '启动中' : _timerText) : '开始录像',
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ],
        ),
      ),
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

class _ControlLabel extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  const _ControlLabel({required this.label, this.selected = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: selected ? AppColors.accent : const Color(0x73000000),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(label, style: const TextStyle(color: Colors.white)),
          ),
        ),
      ),
    );
  }
}
