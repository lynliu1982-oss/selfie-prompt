import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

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
  late final SelfiePromptController _controller;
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

  Future<void> _openQuickSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => _QuickSettingsSheet(
        settings: _settings,
        onChange: (next) async {
          await widget.library.updateSettings(next);
          if (mounted) setState(() {});
        },
      ),
    );
    if (mounted) setState(() {});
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

          // 顶部栏：返回 / 句进度 / 语种 chip / 设置。SafeArea 避让刘海与状态栏。
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  children: [
                    _IconCircleButton(
                      icon: Icons.arrow_back_ios_new,
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 10),
                    _ProgressCapsule(controller: _controller),
                    const SizedBox(width: 10),
                    Flexible(
                      child: _LocaleChip(
                        label: _controller.localeLabel,
                        errorCode: _controller.localeErrorCode,
                      ),
                    ),
                    const SizedBox(width: 10),
                    _IconCircleButton(
                      icon: Icons.tune,
                      onTap: _openQuickSettings,
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 右上角分段电平条：只在量表子树监听 controller，避免整页随 10Hz 电平重建。
          Positioned(
            top: 56,
            right: 16,
            child: ListenableBuilder(
              listenable: _controller,
              builder: (context, _) =>
                  _LevelMeter(level: _controller.micLevel),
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

          // 右上角 REC 角标：录制时出现，停止消失。
          if (_controller.isRecording)
            Positioned(
              top: 96,
              right: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFE53935).withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'REC',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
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

class _ProgressCapsule extends StatelessWidget {
  final SelfiePromptController controller;

  const _ProgressCapsule({required this.controller});

  @override
  Widget build(BuildContext context) {
    final model = controller.model;
    final current = (model.currentSegmentIndex + 1)
        .clamp(1, model.totalSegments)
        .toString()
        .padLeft(2, '0');
    final total = model.totalSegments.toString().padLeft(2, '0');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '$current/$total',
        style: const TextStyle(color: Colors.white, fontSize: 14),
      ),
    );
  }
}

/// 识别语种展示：三态——解析中 / 成功（原生回传 displayName）/ 失败（错误码）。
/// 文案只渲染原生回传结果；宽度受限 + 单行省略，窄屏不溢出。
class _LocaleChip extends StatelessWidget {
  final String? label;
  final String? errorCode;

  const _LocaleChip({required this.label, this.errorCode});

  String get _text {
    if (label != null && label!.isNotEmpty) return '识别：$label';
    if (errorCode != null) return '识别：不可用（$errorCode）';
    return '识别：解析中…';
  }

  @override
  Widget build(BuildContext context) {
    final maxWidth = MediaQuery.of(context).size.width * 0.55;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            _text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
        ),
      ),
    );
  }
}

/// 平台预览失败兜底占位：黑底 + 图标 + 失败原因，不允许白屏。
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
        // 底部提示词框底/边框不透明度 15%，文字保持原样不透明，保证可读。
        color: Colors.black.withValues(alpha: 0.15),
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
                onTap: controller.reset,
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

/// 提词过程中的快捷设置面板。
class _QuickSettingsSheet extends StatefulWidget {
  final AppSettings settings;
  final ValueChanged<AppSettings> onChange;

  const _QuickSettingsSheet({required this.settings, required this.onChange});

  @override
  State<_QuickSettingsSheet> createState() => _QuickSettingsSheetState();
}

class _QuickSettingsSheetState extends State<_QuickSettingsSheet> {
  late AppSettings _draft = widget.settings;

  void _update(AppSettings next) {
    setState(() => _draft = next);
    widget.onChange(next);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '显示设置',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                const Text('提示词字号', style: TextStyle(fontSize: 14)),
                Expanded(
                  child: Slider(
                    value: _draft.fontSize,
                    min: 14,
                    max: 26,
                    divisions: 6,
                    activeColor: AppColors.accent,
                    label: _draft.fontSize.round().toString(),
                    onChanged: (v) => _update(_draft.copyWith(fontSize: v)),
                  ),
                ),
                SizedBox(
                  width: 32,
                  child: Text(
                    _draft.fontSize.round().toString(),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 14,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('前置镜头镜像', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '自拍预览左右翻转，和镜子一致',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              value: _draft.mirror,
              activeTrackColor: AppColors.accent,
              onChanged: (v) => _update(_draft.copyWith(mirror: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动滚动', style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                '朗读时文字自动跟随当前句',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              value: _draft.autoScroll,
              activeTrackColor: AppColors.accent,
              onChanged: (v) => _update(_draft.copyWith(autoScroll: v)),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(24),
                  ),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('完成'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
