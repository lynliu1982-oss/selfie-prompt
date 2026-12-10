import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../alignment/text_normalizer.dart';
import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../capture/record_format.dart';
import '../coordinator/selfie_prompt_controller.dart';
import '../data/prompt_library.dart';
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
  static const _floatingPrompt = MethodChannel('selfie_prompt/floating_prompt');
  late final SelfiePromptController _controller;
  bool _floatingActive = false;
  bool _floatingStarting = false;
  int? _lastFloatingReadPrefix;
  int _floatingOffset = 0;
  bool? _lastFloatingListening;
  bool? _lastFloatingAutoScroll;
  final _currentSentenceKey = GlobalKey();
  int _lastScrolledSentence = 0;
  String? _shownErrorKey;
  String? _previewError;
  String? _initError;
  bool _firstFrameLogged = false;
  Timer? _uiRefreshTimer;

  AppSettings get _settings => widget.library.settings;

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
      if (_controller.recordingActive) setState(() {});
    });
  }

  @override
  void dispose() {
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

  Future<void> _toggleRecord() async {
    DiagLog.instance.log('record_tap', {'recording': _controller.isRecording});
    try {
      if (_controller.isRecording) {
        final video = await _controller.stopRecording();
        if (video != null && mounted) {
          final size = formatFileSize(video.fileSizeBytes);
          final albumText = video.albumSaved
              ? '，已存入相册'
              : (video.albumErrorCode != null
                    ? '，相册未保存：${video.albumErrorMessage ?? video.albumErrorCode}'
                    : '');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '视频已保存，时长 ${video.duration.toStringAsFixed(1)} 秒，$size$albumText',
              ),
            ),
          );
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

  Future<void> _updateSettings(AppSettings settings) async {
    await widget.library.updateSettings(settings);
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('轻点悬浮窗，用前进和后退按钮翻页')),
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
                      builder: (context, _) => _LevelMeter(
                        level: _controller.isRecording
                            ? _controller.micLevel
                            : 0,
                      ),
                    ),
                    _ControlLabel(
                      label: '字号',
                      control: PopupMenuButton<double>(
                        tooltip: '调整字号',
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
                        child: _ControlBadge(
                          value: '${_settings.fontSize.round()}',
                        ),
                      ),
                    ),
                    _ControlLabel(
                      label: '镜像',
                      control: _toggleBadge(
                        '镜像',
                        _settings.mirror,
                        _toggleMirror,
                      ),
                    ),
                    _ControlLabel(
                      label: '自动滚动',
                      control: _toggleBadge(
                        '自动滚动',
                        _settings.autoScroll,
                        () => _updateSettings(
                          _settings.copyWith(autoScroll: !_settings.autoScroll),
                        ),
                      ),
                    ),
                    if (_supportsFloatingPrompt)
                      _ControlLabel(
                        label: '悬浮',
                        control: IconButton(
                          tooltip: _floatingActive ? '关闭悬浮提词' : '悬浮提词',
                          isSelected: _floatingActive,
                          onPressed: _floatingStarting ? null : _toggleFloatingPrompt,
                          icon: const Icon(Icons.picture_in_picture_alt_outlined),
                          selectedIcon: const Icon(Icons.picture_in_picture_alt),
                          color: AppColors.accent,
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xAA000000),
                          ),
                        ),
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

  const _PromptSheet({
    required this.controller,
    required this.currentSentenceKey,
    required this.fontSize,
    required this.onPrimary,
    required this.onRecord,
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

  const _ActionRow({
    required this.controller,
    required this.onPrimary,
    required this.onRecord,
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
        SizedBox(width: leftWidth),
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
              active ? (starting ? '启动中' : _timerText) : '录像',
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
  final Widget control;

  const _ControlLabel({required this.label, required this.control});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: SizedBox(
        width: 60,
        child: Column(
          children: [
            control,
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _toggleBadge(String label, bool selected, VoidCallback onTap) {
  return Semantics(
    label: label,
    toggled: selected,
    button: true,
    child: GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 46,
        height: 28,
        padding: const EdgeInsets.all(4),
        alignment: selected ? Alignment.centerRight : Alignment.centerLeft,
        decoration: BoxDecoration(
          color: selected ? AppColors.accent : const Color(0xAA505050),
          borderRadius: BorderRadius.circular(20),
        ),
        child: const DecoratedBox(
          decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle),
          child: SizedBox.square(dimension: 20),
        ),
      ),
    ),
  );
}

class _ControlBadge extends StatelessWidget {
  final String value;
  final bool selected;

  const _ControlBadge({required this.value, this.selected = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? AppColors.accent : const Color(0xAA000000),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(value, style: const TextStyle(color: Colors.white)),
    );
  }
}
