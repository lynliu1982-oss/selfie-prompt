import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../capture/native_capture.dart';
import '../capture/record_format.dart';
import '../coordinator/selfie_prompt_controller.dart';
import '../data/local_file.dart';
import '../data/prompt_library.dart';
import '../diag/diag_log.dart';
import '../i18n/app_strings.dart';
import '../prompt/panel_geometry.dart';
import '../prompt/prompt_text_view.dart';
import 'playback_page.dart';

/// 提词页：全屏前置相机（原生 PlatformView）+ 底部磨砂浮层提示词。
class PromptRunnerPage extends StatefulWidget {
  final PromptLibrary library;
  final PromptItem item;
  final bool fromEditor;

  const PromptRunnerPage({
    super.key,
    required this.library,
    required this.item,
    this.fromEditor = false,
  });

  @override
  State<PromptRunnerPage> createState() => _PromptRunnerPageState();
}

enum _Adjustment { font, opacity }

class _PromptRunnerPageState extends State<PromptRunnerPage> {
  late final SelfiePromptController _controller;
  final _currentSentenceKey = GlobalKey();
  String? _previewError;
  String? _initError;
  bool _firstFrameLogged = false;
  Timer? _uiRefreshTimer;

  /// 设置下拉面板是否展开；语言子列表是否展开。
  bool _settingsOpen = false;
  bool _languageOpen = false;

  /// 提示板当前矩形（拖动中实时值）；null 时用设置里记住的比例，
  /// 设置里也没有则默认位（控制面板上方、左右各留 12）。
  /// 只有提示板能移动/缩放，控制面板是独立组件固定在底部，不跟着动；
  /// 提示板下沿始终停在控制面板上方。拖完把比例存回设置。
  Rect? _panelRect;
  Rect? _wideFractions;

  Rect _rail(Size size) {
    final pads = MediaQuery.paddingOf(context);
    final width = (size.width * .16).clamp(118.0, 152.0);
    final top = pads.top + 8;
    return Rect.fromLTWH(size.width - pads.right - width - 10, top,
        width, size.height - top - pads.bottom - 8);
  }

  Rect _wideBounds(Size size) {
    final rail = _rail(size);
    return Rect.fromLTRB(MediaQuery.paddingOf(context).left + 64,
        rail.top, rail.left - 8, rail.bottom);
  }

  Rect _wideBoard(Size size) {
    final area = _wideBounds(size);
    final saved = _wideFractions ?? _settings.landscapeBoard;
    final width = ((saved?.width ?? 0) * area.width);
    final minWidth = area.width.clamp(0.0, 180.0);
    final w = (saved == null ? size.width * .28 : width).clamp(minWidth, area.width);
    final h = ((saved?.height ?? 1) * area.height)
        .clamp(area.height.clamp(0.0, 160.0), area.height);
    final x = ((saved?.left ?? 1) * area.width).clamp(0.0, area.width - w);
    final y = ((saved?.top ?? 0) * area.height).clamp(0.0, area.height - h);
    return Rect.fromLTWH(area.left + x, area.top + y, w, h);
  }

  void _dragWide(Size size, Offset delta, {required bool resize}) {
    final area = _wideBounds(size);
    final r = _wideBoard(size);
    final x = resize ? r.left : (r.left + delta.dx).clamp(area.left, area.right - r.width + .0001);
    final y = (r.top + delta.dy).clamp(area.top, resize
        ? (r.bottom - 160).clamp(area.top, area.bottom)
        : area.bottom - r.height + .0001);
    final w = resize ? (r.width + delta.dx).clamp(
        (area.right - x).clamp(0.0, 180.0), area.right - x) : r.width;
    setState(() => _wideFractions = Rect.fromLTWH(
        (x - area.left) / area.width, (y - area.top) / area.height,
        w / area.width, (resize ? r.bottom - y : r.height) / area.height));
  }

  /// 底部控制区实测高度（算提示板默认高度用）与控制面板上沿位置：
  /// 提示板默认底沿略高于控制面板上沿，拖动/缩放也不越过这条线；
  /// 提词板可滑入收音条所在区域，保留与控制面板的 4 点间距。
  final _controlKey = GlobalKey();
  final _panelKey = GlobalKey();
  double _controlHeight = 176;
  double? _panelTop;

  double _maxBoardBottom(Size size) =>
      ((_panelTop ?? size.height - 190) - 4).clamp(160.0, size.height);

  Rect _effectivePanelRect(Size size) {
    final maxBottom = _maxBoardBottom(size);
    final rect = _panelRect ??
        (_settings.hasPanelRect
            ? Rect.fromLTWH(
                _settings.panelLeft! * size.width,
                _settings.panelTop! * size.height,
                _settings.panelWidth! * size.width,
                _settings.panelHeight! * size.height,
              )
            : Rect.fromLTWH(
                12,
                MediaQuery.paddingOf(context).top + 68,
                size.width - 24,
                _defaultBoardHeight(size, maxBottom),
              ));
    final width = rect.width.clamp(240.0, size.width);
    final height = rect.height.clamp(160.0, maxBottom);
    return Rect.fromLTWH(
      rect.left.clamp(-width + 80, size.width - 80),
      rect.top.clamp(0.0, maxBottom - height),
      width,
      height,
    );
  }

  double _defaultBoardHeight(Size size, double maxBottom) =>
      ((size.height - _controlHeight) * .29).clamp(160.0, maxBottom);

  void _movePanel(Offset delta) {
    final size = MediaQuery.of(context).size;
    if (size.width > size.height) return _dragWide(size, delta, resize: false);
    final rect = _effectivePanelRect(size);
    setState(() {
      _panelRect = Rect.fromLTWH(
        (rect.left + delta.dx).clamp(-rect.width + 80, size.width - 80),
        (rect.top + delta.dy)
            .clamp(0.0, _maxBoardBottom(size) - rect.height),
        rect.width,
        rect.height,
      );
    });
  }

  /// 右上角标拉大小：底部基线不变，往上拉从上面长高，
  /// 往下拉从上面变矮；左右拉改宽度，左边缘不动。
  void _resizePanel(Offset delta) {
    final size = MediaQuery.of(context).size;
    if (size.width > size.height) return _dragWide(size, delta, resize: true);
    final rect = _effectivePanelRect(size);
    setState(() {
      _panelRect = resizeBoardFromTopRight(
        rect,
        delta,
        maxWidth: size.width,
      );
    });
  }

  void _persistPanelRect() {
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      _updateSettings(_settings.copyWith(landscapeBoard: _wideFractions));
      return;
    }
    final rect = _panelRect;
    if (rect == null) return;
    final size = MediaQuery.of(context).size;
    _updateSettings(_settings.copyWith(
      panelLeft: rect.left / size.width,
      panelTop: rect.top / size.height,
      panelWidth: rect.width / size.width,
      panelHeight: rect.height / size.height,
    ));
  }

  /// 双击移动角标：提示板回到默认位置（控制面板上方）。
  void _resetPanel() {
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      setState(() => _wideFractions = null);
      _updateSettings(_settings.copyWith(resetLandscape: true));
      return;
    }
    setState(() => _panelRect = null);
    _updateSettings(_settings.copyWith(clearPanelRect: true));
  }

  /// 设置下拉挂在 Overlay 上（盖在提词、浮层、原生预览之上），而不放在 Stack 里。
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
        final wide = !_controller.audioActive && MediaQuery.orientationOf(context) == Orientation.landscape;
        final top = wide ? MediaQuery.paddingOf(context).top + 62 : _controller.audioActive ? 64.0 : 104.0;
        // 下拉总高（约 444）比齿轮到提词板的距离长，短屏上底部会被视口裁掉、
        // 看着像被提词板压住；限高＋可滚，正常屏上一点不变。
        final maxHeight = MediaQuery.of(context).size.height - top - 16;
        return Positioned(
          top: top,
          left: wide ? MediaQuery.paddingOf(context).left + 12 : null,
          right: wide ? null : 16,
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

  Future<bool> _hasAccess(String feature) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return true;
    const channel = MethodChannel('selfie_prompt/capture');
    final allowed = await channel.invokeMethod<bool>('checkFeatureAccess', feature);
    return mounted && allowed == true;
  }

  Future<void> _toggleTracking() async {
    final enabled = !_settings.autoScroll;
    if (enabled && !await _hasAccess('tracking')) return;
    if (!enabled) _controller.scroll.stopFollowing();
    await _updateSettings(_settings.copyWith(autoScroll: enabled));
    if (mounted) _onControllerChanged();
  }

  late bool _boardVisible = !widget.fromEditor;
  _Adjustment? _adjustment;

  void _toggleBoard() {
    setState(() {
      _boardVisible = !_boardVisible;
      _adjustment = null;
    });
    if (_boardVisible) {
      _onControllerChanged();
    } else {
      _controller.scroll.stopFollowing();
    }
  }

  void _toggleAdjustment(_Adjustment item) {
    setState(() => _adjustment = _adjustment == item ? null : item);
  }

  Widget? _adjustmentBar() {
    final item = _adjustment;
    if (item == null) return null;
    final font = item == _Adjustment.font;
    final value = font ? _settings.fontSize : _settings.sheetOpacity * 100;
    return _LightGlass(
      opacity: .78,
      borderRadius: BorderRadius.circular(25),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(children: [
          Expanded(
            flex: 2,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                _t(font ? 'fontSize' : 'sheetOpacity'),
                softWrap: true,
                style: const TextStyle(
                  color: AppColors.homeText,
                  fontSize: 15,
                  height: 1.2,
                ),
              ),
            ),
          ),
          Expanded(flex: 3, child: Slider(
            key: ValueKey(item),
            min: font ? 14 : 0, max: font ? 34 : 90,
            divisions: font ? 10 : 9,
            activeColor: AppColors.accent,
            inactiveColor: Colors.black26, thumbColor: Colors.white,
            value: value.clamp(font ? 14.0 : 0.0, font ? 34.0 : 90.0),
            onChanged: (v) {
              unawaited(_updateSettings(font
                  ? _settings.copyWith(fontSize: v)
                  : _settings.copyWith(sheetOpacity: v / 100)));
              setState(() {});
            },
          )),
          Text(font ? '${value.round()}' : '${value.round()}%',
            style: const TextStyle(color: AppColors.homeText,
              fontFeatures: [FontFeature.tabularFigures()])),
        ]),
      ),
    );
  }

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
    if (!_settingsOpen && !_languageOpen && _adjustment == null) return;
    setState(() {
      _adjustment = null;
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
      _syncPreviewError();
      if (!_controller.audioActive && !_boardVisible) return;
      if (!_settings.autoScroll) {
        _controller.scroll.stopFollowing();
        return;
      }
      // 连续平滑跟随：目标按当前句已读比例小步前移，逐帧靠拢，
      // 不再整句读完才跳。拖动暂停期间 followTo 只更新目标不抢位置。
      final model = _controller.model;
      final sentence = model.currentSegmentIndex;
      final segment = model.segments.isEmpty
          ? null
          : model.segments[sentence.clamp(0, model.segments.length - 1)];
      final fraction = segment == null || segment.normalizedLength == 0
          ? 0.0
          : ((model.displayPrefix - segment.normStart) /
                  segment.normalizedLength)
              .clamp(0.0, 1.0);
      final row = _currentSentenceKey.currentContext?.findRenderObject();
      if (row == null) return;
      // 录音页字号比设置大 6（见 _buildAudioMode），行高按实际字号算。
      final fontSize = _controller.audioActive
          ? (_settings.fontSize + 6).clamp(14.0, 34.0)
          : _settings.fontSize;
      _controller.scroll.followTo(row, fraction, fontSize * 1.6);
    });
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

  Future<void> _onPrimary() async {
    try {
      await _controller.primaryAction();
    } on NativeCaptureException catch (_) {
    }
  }

  Future<void> _showPlayback({
    required String path,
    required bool isAudio,
    required double durationSeconds,
    required int sizeBytes,
  }) async {
    try {
      await _controller.suspendForPlayback();
      if (!mounted) return;
      final decision = await Navigator.of(context).push<PlaybackDecision>(
        MaterialPageRoute(builder: (_) => PlaybackPage(
          path: path, isAudio: isAudio, durationSeconds: durationSeconds,
          lang: _lang, languageSetting: _settings.language,
          sizeBytes: sizeBytes, title: widget.item.title,
        )),
      );
      if (decision == PlaybackDecision.discard) await _deleteFile(path);
    } finally {
      if (mounted) {
        _controller.clearLastRecordingResult();
        await _controller.resumeAfterPlayback();
      }
    }
  }

  Future<void> _deleteFile(String path) async {
    // 网页预览没有本地文件，localFileDelete 在 web 上为空操作。
    await localFileDelete(path);
  }

  Future<void> _toggleRecord() async {
    if (_controller.isAudioStarting || _controller.isAudioRecording) {
      return;
    }
    // 启动中再点不是取消，只是还没起起来：提示等一下，不打断启动。
    if (_controller.isStarting) {
      return;
    }
    DiagLog.instance.log('record_tap', {'recording': _controller.isRecording});
    try {
      if (_controller.isRecording) {
        final video = await _controller.stopRecording();
        if (video != null && mounted) {
          await _showPlayback(
            path: video.path,
            isAudio: false,
            durationSeconds: video.duration,
            sizeBytes: video.fileSizeBytes ?? 0,
          );
        }
      } else {
        if (!await _hasAccess('video')) return;
        await _controller.startRecording();
      }
    } catch (_) {
      // 不弹提示框，失败静默。
    }
  }

  Future<void> _toggleAudioRecord() async {
    if (_controller.recordingActive) {
      return;
    }
    // 点“开始录音”后正在启动时，再点红色按钮不是取消：提示等一下，
    // 否则启动会被打断，看起来就像“要点两次才开始录”。
    if (_controller.isAudioStarting) {
      return;
    }
    DiagLog.instance.log('audio_record_tap', {'recording': _controller.isAudioRecording});
    try {
      if (_controller.isAudioRecording) {
        final audio = await _controller.stopAudioRecording();
        if (audio != null && mounted) {
          await _showPlayback(
            path: audio.path,
            isAudio: true,
            durationSeconds: audio.duration,
            sizeBytes: audio.fileSizeBytes ?? 0,
          );
        }
      } else {
        if (!await _hasAccess('audio')) return;
        await _controller.startAudioRecording();
      }
    } catch (_) {
      // 不弹提示框，失败静默。
    }
  }

  /// 重来：提示词回到开头、计时清零，重新开始录。
  /// 正在录音时先走正常停止（进回放页放弃/存储），停完再回到开头；
  /// 启动中不打断，只提示等一下。
  Future<void> _restartPrompt() async {
    if (_controller.isAudioStarting) {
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
  }

  /// 暂停 / 继续录像（只在已在录时出现；启动中点它无动作）。
  Future<void> _togglePause() async {
    try {
      if (_controller.isPaused) {
        await _controller.resumeRecording();
      } else {
        await _controller.pauseRecording();
      }
    } on NativeCaptureException catch (_) {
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
    } on NativeCaptureException catch (_) {
    }
  }

  /// 切到录音页：只切换页面，不自动开录；到了录音页点录音才开始录。
  void _enterAudioMode() {
    if (_controller.recordingActive) {
      return;
    }
    _closeSettings();
    _controller.enterAudioMode();
  }

  /// 切回录像页：只切换页面；正在录音时先拦住。
  void _exitAudioMode() {
    if (_controller.isAudioStarting || _controller.isAudioRecording) {
      return;
    }
    _closeSettings();
    _controller.exitAudioMode();
  }

  Future<void> _toggleCamera() async {
    if (_controller.recordingActive ||
        _controller.isAudioStarting ||
        _controller.isAudioRecording) {
      return;
    }
    try {
      if (!await _hasAccess('camera')) return;
      await _controller.switchCamera(mirror: _settings.mirror);
    } on NativeCaptureException catch (_) {
    }
  }

  Future<void> _updateSettings(AppSettings settings) async {
    final previousLanguage = _settings.language;
    await widget.library.updateSettings(settings);
    if (!mounted) return;
    if (previousLanguage != settings.language) {
      unawaited(_controller.setRecognitionLanguage(settings.language));
    }
    setState(() {});
  }

  Future<void> _toggleMirror() async {
    final mirror = !_settings.mirror;
    try {
      await _controller.capture.setPreviewMirror(mirror);
      await _updateSettings(_settings.copyWith(mirror: mirror));
    } on NativeCaptureException catch (_) {
      // 不弹提示框，失败静默（镜像开关保持原样）。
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
                      const Spacer(),
                      // 录制状态已移到控制面板下面，顶栏只剩齿轮。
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
                      key: const ValueKey('audio-board'),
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
                // 面板外右上角收音条；面板只放工具栏；recording 状态在面板下面、无框。
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 15),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 收音条：面板外右上角。
                      Align(
                        alignment: Alignment.topRight,
                        child: ListenableBuilder(
                          listenable: _controller,
                          builder: (context, _) =>
                              _LevelMeter(level: _controller.micLevel),
                        ),
                      ),
                      const SizedBox(height: 6),
                      _SilverPanel(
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
                            onRetake: _restartPrompt,
                            onPause: _toggleAudioPause,
                            onRecord: _toggleAudioRecord,
                            onSelectVideo: _exitAudioMode,
                            onSelectAudio: () {},
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      // recording 状态：面板下面，无框（红点 + 文字）。
                      SizedBox(
                        height: 24,
                        child: Center(
                          child: ListenableBuilder(
                            listenable: _controller,
                            builder: (context, _) => Row(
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
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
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
    final wide = size.width > size.height;
    final safe = MediaQuery.paddingOf(context);
    if (!wide) WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || MediaQuery.sizeOf(context) != size) return;
      final box =
          _controlKey.currentContext?.findRenderObject() as RenderBox?;
      final panelBox =
          _panelKey.currentContext?.findRenderObject() as RenderBox?;
      final panelTop = panelBox?.localToGlobal(Offset.zero).dy;
      final heightChanged =
          box != null && (box.size.height - _controlHeight).abs() > 0.5;
      final topChanged = panelTop != null &&
          (_panelTop == null || (panelTop - _panelTop!).abs() > 0.5);
      if (heightChanged || topChanged) {
        setState(() {
          if (box != null) _controlHeight = box.size.height;
          if (panelTop != null) _panelTop = panelTop;
        });
      }
    });
    final controls = _ControlColumn(
              key: _controlKey,
              panelKey: _panelKey,
              boardVisible: _boardVisible,
              onToggleBoard: _toggleBoard,
              tracking: _settings.autoScroll,
              onTracking: _toggleTracking,
              adjustmentBar: wide ? null : _adjustmentBar(),
              onTypography: () => _toggleAdjustment(_Adjustment.font),
              onSettings: () => _toggleAdjustment(_Adjustment.opacity),
              onCamera: _toggleCamera,
              controller: _controller,
              lang: _lang,
              onPrimary: _onPrimary,
              onRecord: _toggleRecord,
              onAudioRecord: _enterAudioMode,
              onTogglePause: _togglePause,
            );
    final panelRect = wide ? _wideBoard(size) : _effectivePanelRect(size);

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

          if (_adjustment != null)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSettings,
                child: const SizedBox.expand(),
              ),
            ),

          Positioned(
            top: MediaQuery.paddingOf(context).top + 6,
            left: wide ? safe.left + 10 : 14, right: wide ? null : 14,
            child: Row(children: [
              IconButton(
                style: IconButton.styleFrom(backgroundColor: Colors.black54),
                icon: const Icon(Icons.arrow_back_ios_new, color: AppColors.accent),
                onPressed: () => Navigator.maybePop(context),
              ),
              const SizedBox(width: 10),
              if (wide)
                IconButton(
                  tooltip: _t('settings'),
                  style: IconButton.styleFrom(backgroundColor: Colors.black54),
                  onPressed: _toggleSettings, icon: const Icon(Icons.settings, color: Colors.white),
                )
              else const Expanded(child: Text('Teleprompter',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontSize: 18,
                    fontWeight: FontWeight.w600))),
            ]),
          ),

          // 提示板：只有它能移动/缩放（顶部拖动、右上角标缩放，
          // 双击移动角标回默认），下沿停在控制面板上方，四角圆角。
          Positioned.fromRect(
            key: const ValueKey('capture-board'),
            rect: panelRect,
            child: Offstage(
              offstage: !_boardVisible,
              child: _PromptBoard(
                controller: _controller,
                currentSentenceKey: _currentSentenceKey,
                fontSize: _settings.fontSize,
                sheetOpacity: _settings.sheetOpacity,
                onMovePanel: _movePanel,
                onResizePanel: _resizePanel,
                onPanelDragEnd: _persistPanelRect,
                onResetPanel: _resetPanel,
                onBackgroundTap: _closeSettings,
              ),
            ),
          ),

          if (wide && (_controller.isFallback || _controller.isCompleted) && _boardVisible)
            Positioned(left: safe.left + 12, bottom: safe.bottom + 10,
              width: (_wideBounds(size).width * .4).clamp(100.0, 190.0),
              child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                child: _PrimaryPill(controller: _controller,onTap: _onPrimary))),
          if (wide && _adjustment != null)
            Positioned(right: size.width - _wideBounds(size).right,
              bottom: safe.bottom + 14, width: _wideBounds(size).width.clamp(0.0, 330.0),
              child: _adjustmentBar()!),
          if (wide)
            Positioned.fromRect(rect: _rail(size), child: controls)
          else
            Positioned(
              left: 12, right: 12,
              bottom: safe.bottom.clamp(6.0, double.infinity),
              child: controls,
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
  final Color tint;
  final Widget child;

  const _LightGlass({
    this.width,
    this.height,
    required this.borderRadius,
    this.tint = Colors.white,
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
            color: tint.withValues(alpha: opacity),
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

class _SilverPanel extends StatelessWidget {
  final Widget child;
  const _SilverPanel({super.key, required this.child});

  @override
  Widget build(BuildContext context) => _LightGlass(
    borderRadius: BorderRadius.circular(24),
    tint: const Color(0xFFCCD2DC),
    opacity: .76,
    child: child,
  );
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

/// 提示板：只有提示词文字，左上角标拖动移动、右上角标拖动缩放，
/// 四角圆角（含下沿），下沿停在控制面板上方。控制面板是独立组件，
/// 不随提示板移动/缩放。
class _PromptBoard extends StatelessWidget {
  final SelfiePromptController controller;
  final GlobalKey currentSentenceKey;
  final double fontSize;
  final ValueChanged<Offset> onMovePanel;
  final ValueChanged<Offset> onResizePanel;
  final VoidCallback onPanelDragEnd;
  final VoidCallback onResetPanel;
  final VoidCallback? onBackgroundTap;

  /// 提示板黑色底色的深浅，来自全局设置里的滑轨（0–0.90，默认 0.30）。
  final double sheetOpacity;

  const _PromptBoard({
    required this.controller,
    required this.currentSentenceKey,
    required this.fontSize,
    required this.onMovePanel,
    required this.onResizePanel,
    required this.onPanelDragEnd,
    required this.onResetPanel,
    this.onBackgroundTap,
    this.sheetOpacity = 0.30,
  });

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.all(Radius.circular(24));
    return Stack(
      children: [
        Positioned.fill(
          child: Container(
            decoration: BoxDecoration(
              // 提示板底色：全局设置里的提示板透明度滑轨（默认黑 30%）。
              color: Colors.black.withValues(alpha: sheetOpacity),
              borderRadius: radius,
              border: Border.all(color: const Color(0x2EFFFFFF)),
            ),
            child: ClipRRect(
              borderRadius: radius,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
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
                    // 固定黄标：钉在提示板正中间左侧，像一把标尺；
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
          ),
        ),
        // 与角标等高的拖动区。角标在上层，保留各自的手势。
        Positioned(
          left: 0, right: 0, top: 0, height: 44,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onBackgroundTap,
            onPanUpdate: (details) => onMovePanel(details.delta),
            onPanEnd: (_) => onPanelDragEnd(),
          ),
        ),
        // 左上角标：按住拖动移动提示板，双击回到默认位。
        Positioned(
          top: 0,
          left: 0,
          child: _PanelHandle(
            icon: Icons.open_with,
            onDrag: onMovePanel,
            onDragEnd: onPanelDragEnd,
            onDoubleTap: onResetPanel,
          ),
        ),
        // 右上角标：按住拖动改提示板大小，底部基线不变、从上面长高变矮。
        Positioned(
          top: 0,
          right: 0,
          child: _PanelHandle(
            icon: Icons.open_in_full,
            onDrag: onResizePanel,
            onDragEnd: onPanelDragEnd,
          ),
        ),
      ],
    );
  }
}

/// 控制区：独立组件固定在底部（已录信息、收音条、控制面板、
/// recording），不随提示板移动/缩放。
class _ControlColumn extends StatelessWidget {
  final GlobalKey panelKey;
  final bool boardVisible;
  final VoidCallback onToggleBoard;
  final bool tracking;
  final Widget? adjustmentBar;
  final VoidCallback onTracking, onTypography, onSettings, onCamera;
  final SelfiePromptController controller;
  final String lang;
  final VoidCallback onPrimary;
  final VoidCallback onRecord;
  final VoidCallback onAudioRecord;
  final VoidCallback onTogglePause;

  const _ControlColumn({
    super.key,
    required this.panelKey,
    required this.boardVisible,
    required this.onToggleBoard,
    required this.tracking,
    required this.adjustmentBar,
    required this.onTracking,
    required this.onTypography,
    required this.onSettings,
    required this.onCamera,
    required this.controller,
    required this.lang,
    required this.onPrimary,
    required this.onRecord,
    required this.onAudioRecord,
    required this.onTogglePause,
  });

  Widget _rail(BuildContext context) {
    final active = controller.recordingActive;
    final paused = controller.isPaused;
    return _SilverPanel(
      key: panelKey,
      child: LayoutBuilder(builder: (context, constraints) {
        final height = constraints.maxHeight;
        final diameter = ((height - 68) / 5).clamp(32.0, 52.0);
        Widget button(String key, Widget icon, VoidCallback? tap, {
          String? label, bool? selected, bool dark = false, bool record = false,
        }) {
          final color = selected == true ? AppColors.accent
              : record ? AppColors.coral : AppColors.lightControl;
          return Semantics(toggled: selected, child: SizedBox.square(
            dimension: diameter,
            child: IconButton(
              key: ValueKey(key),
              tooltip: AppStrings.text(lang, label ?? key),
              onPressed: tap,
              style: IconButton.styleFrom(
                minimumSize: Size.zero, padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: const CircleBorder(), backgroundColor: color,
                disabledBackgroundColor: color.withValues(alpha: .55),
                disabledForegroundColor: Colors.black38,
                foregroundColor: record ? Colors.white : AppColors.homeText,
                side: const BorderSide(color: Colors.white54, width: .7),
              ),
              icon: icon,
            ),
          ));
        }
        Widget pair(Widget left, Widget right) => Row(
          textDirection: TextDirection.ltr, mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [left, right],
        );
        return Padding(
          key: const ValueKey('control-content'),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _LevelMeter(level: controller.micLevel),
            SizedBox(height: 23, child: FittedBox(fit: BoxFit.scaleDown,
              child: Row(key: const ValueKey('record-timer'),mainAxisSize: MainAxisSize.min, children: [
                _BreathingDot(breathing: active && !paused, lit: active),
                const SizedBox(width: 5),
                Text(controller.isStarting ? AppStrings.text(lang,'starting')
                    : formatRecordElapsed(active ? controller.recordElapsed : Duration.zero),
                  style: const TextStyle(color: AppColors.homeText, fontSize: 17,
                    fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
              ]))),
            button('flip-camera', const Icon(Icons.cameraswitch_outlined),
                active ? null : onCamera, label: 'flipCamera'),
            pair(
              button('autoScroll', Icon(tracking ? Icons.graphic_eq : Icons.pan_tool_outlined),
                  onTracking, selected: tracking),
              button('toggle-prompt-board', Icon(boardVisible ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined), onToggleBoard, label: 'promptBoard', selected: boardVisible),
            ),
            pair(
              button('fontSize', const Text('Aa',style: TextStyle(fontSize: 17,fontWeight: FontWeight.w600,
                color: AppColors.homeText)), onTypography, dark: true),
              button('sheetOpacity', const Icon(Icons.tune), onSettings, dark: true),
            ),
            pair(
              button('retake', const Icon(Icons.refresh), () => controller.retakeRecording()),
              button('pause', Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                  controller.isRecording ? onTogglePause : null, label: paused ? 'resume' : 'pause'),
            ),
            pair(
              button('video', Icon(active ? Icons.stop_rounded : Icons.fiber_manual_record, size: 30),
                  controller.isStarting ? null : onRecord, record: true),
              button('audioRecord', const Icon(Icons.mic_none), active ? null : onAudioRecord),
            ),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 14),
              child: LinearProgressIndicator(
                value: controller.model.progress, minHeight: 4, borderRadius: BorderRadius.circular(2),
                color: AppColors.accent, backgroundColor: Colors.black26, stopIndicatorRadius: 0, trackGap: 0,
              )),
          ]),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.orientationOf(context) == Orientation.landscape) return _rail(context);
    return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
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
        Row(textDirection: TextDirection.ltr, children: [
          Expanded(child: Align(alignment: Alignment.centerLeft,
            child: FittedBox(fit: BoxFit.scaleDown, child: DecoratedBox(
              decoration: const ShapeDecoration(color: Colors.black54, shape: StadiumBorder()),
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                child: _LevelMeter(level: controller.micLevel)),
            )),
          )),
          Expanded(child: Center(child: DecoratedBox(
            key: const ValueKey('record-timer'),
            decoration: const ShapeDecoration(color: Colors.black54, shape: StadiumBorder()),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              child: FittedBox(fit: BoxFit.scaleDown, child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 计时器左边的红点：录制中呼吸（明暗+大小），
                  // 暂停时常亮，没录时暗着。
                  _BreathingDot(
                    breathing: controller.recordingActive && !controller.isPaused,
                    lit: controller.recordingActive,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    controller.isStarting ? AppStrings.text(lang, 'startingVideo')
                      : formatRecordElapsed(controller.recordingActive ? controller.recordElapsed : Duration.zero),
                    style: TextStyle(color: controller.isPaused ? AppColors.accent : Colors.white,
                      fontSize: 15, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ],
              )),
            ),
          ))),
          Expanded(child: Align(alignment: Alignment.centerRight, child: IconButton(
            key: const ValueKey('flip-camera'),
            tooltip: AppStrings.text(lang, 'flipCamera'),
            style: IconButton.styleFrom(backgroundColor: Colors.black54),
            onPressed: controller.recordingActive ? null : onCamera,
            icon: const Icon(Icons.cameraswitch_outlined),
          ))),
        ]),
        const SizedBox(height: 6),
        if (adjustmentBar != null) ...[
          adjustmentBar!,
          const SizedBox(height: 6),
        ],
            // 降级 / 完成模式的小胶囊放在面板内的操作行上方。
            _SilverPanel(
              key: panelKey,
              child: Padding(
                key: const ValueKey('control-content'),
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                Row(children: [
                  Expanded(child: Align(alignment: Alignment.centerLeft, child: Semantics(toggled: tracking, child: _Rimmed(child: FilledButton(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      // 去掉默认点击区内缩：布局尺寸就是按钮本身，
                      // 银边才贴得住黄色边缘，不会大一圈错位。
                      minimumSize: const Size(0, 44),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: const StadiumBorder(),
                      backgroundColor: tracking ? AppColors.accent : AppColors.lightControl,
                      foregroundColor: Colors.black),
                    onPressed: onTracking,
                    child: FittedBox(fit: BoxFit.scaleDown, child: Row(
                      mainAxisSize: MainAxisSize.min, children: [
                        Icon(tracking ? Icons.graphic_eq : Icons.pan_tool_outlined, size: 20),
                        const SizedBox(width: 6),
                        Text(lang == 'en' ? 'Voice tracking' : AppStrings.text(lang, 'autoScroll')),
                      ])),
                  ))))),
                  const SizedBox(width: 6),
                  Semantics(
                    toggled: boardVisible,
                    child: _Rimmed(
                      child: IconButton.filled(
                        key: const ValueKey('toggle-prompt-board'),
                        tooltip: AppStrings.text(lang, 'promptBoard'),
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(44),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: EdgeInsets.zero,
                          backgroundColor: boardVisible
                              ? AppColors.accent
                              : AppColors.lightControl,
                          foregroundColor: Colors.black,
                        ),
                        onPressed: onToggleBoard,
                        icon: Icon(boardVisible
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined),
                      ),
                    ),
                  ),
                  _Rimmed(child: IconButton.filled(
                    tooltip: AppStrings.text(lang, 'fontSize'),
                    style: AppColors.toolStyle.copyWith(
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      side: const WidgetStatePropertyAll(BorderSide.none)),
                    onPressed: onTypography,
                    icon: const Text('Aa', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: AppColors.accent)))),
                  _Rimmed(child: IconButton.filled(
                    tooltip: AppStrings.text(lang, 'sheetOpacity'),
                    style: AppColors.toolStyle.copyWith(
                      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      side: const WidgetStatePropertyAll(BorderSide.none)),
                    onPressed: onSettings, icon: const Icon(Icons.tune))),
                ]),
                const SizedBox(height: 10),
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
                      onRetake: () {
                        controller.retakeRecording();
                      },
                      onPause: onTogglePause,
                      onRecord: onRecord,
                      onSelectVideo: () {},
                      onSelectAudio: onAudioRecord,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(1),
                        child: SizedBox(
                          height: 2,
                          child: LinearProgressIndicator(
                            value: controller.model.progress,
                            minHeight: 2,
                            backgroundColor: const Color(0x120F1822),
                            valueColor: const AlwaysStoppedAnimation(AppColors.accent),
                            stopIndicatorRadius: 0,
                            trackGap: 0,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
    );
  }
}

/// 面板角标：30px 深色半透明圆圈，命中区放大到 44px 好按。
/// 按住拖动（移动/缩放），松手回调存位置；移动角标双击回默认位。
class _PanelHandle extends StatelessWidget {
  final IconData icon;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onDragEnd;
  final VoidCallback? onDoubleTap;

  const _PanelHandle({
    required this.icon,
    required this.onDrag,
    required this.onDragEnd,
    this.onDoubleTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (details) => onDrag(details.delta),
      onPanEnd: (_) => onDragEnd(),
      onDoubleTap: onDoubleTap,
      child: Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: const Color(0x8C000000),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0x80FFFFFF)),
          ),
          child: Icon(icon, color: Colors.white, size: 16),
        ),
      ),
    );
  }
}

/// 录像和录音共用的底部工具栏。暂停钮始终占位，录制时可用。
class _ToolbarRow extends StatelessWidget {
  final String lang;
  final bool isAudio;
  final bool active;
  final bool pauseEnabled;
  final bool starting;
  final bool paused;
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
    required this.onRetake,
    required this.onPause,
    required this.onRecord,
    required this.onSelectVideo,
    required this.onSelectAudio,
  });

  @override
  Widget build(BuildContext context) {
    Widget action(String key, IconData icon, VoidCallback? tap, {bool current = false}) {
      final label = AppStrings.text(lang, current && starting ? 'starting' : key);
      return Expanded(child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: double.infinity, height: 44, child: _Rimmed(child: FilledButton(
            style: FilledButton.styleFrom(
              padding: EdgeInsets.zero, minimumSize: Size.zero,
              backgroundColor: current ? AppColors.coral : AppColors.lightControl,
              foregroundColor: current ? Colors.white : AppColors.homeText,
              disabledBackgroundColor: AppColors.lightControl,
              disabledForegroundColor: const Color(0x664C4C51),
              side: BorderSide.none,
              shape: const StadiumBorder()),
            onPressed: tap,
            child: Icon(current && active ? Icons.stop_rounded : icon,
              size: 26, semanticLabel: label),
          ))),
          const SizedBox(height: 5),
          FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1,
            style: const TextStyle(color: Colors.black, fontSize: 12, fontWeight: FontWeight.w600))),
        ]),
      ));
    }

    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      action('retake', Icons.refresh, onRetake),
      action(paused ? 'resume' : 'pause', paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
          pauseEnabled ? onPause : null),
      action('video', Icons.videocam, isAudio ? onSelectVideo : onRecord, current: !isAudio),
      action('audioRecord', Icons.mic_none, isAudio ? onRecord : onSelectAudio, current: isAudio),
    ]);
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

/// 设置下拉：点齿轮后，设置标签一个个从齿轮下面逐个掉下来（依次出现动画），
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
    if (!widget.showCameraItems) pills.add(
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
    if (!widget.showCameraItems) pills.add(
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

/// 设置下拉里的设置药丸：统一 252 宽、靠右对齐，字贴左、开关 / 数值贴右。
/// 与字号药丸、语言宫格同宽：160 时英文长标签（Follow reading）+ 开关
/// 会超出内容宽，开关被推出药丸右缘裁掉，Language 与 English 也会挤在一起。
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
      width: 252,
      height: 44,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, style: const TextStyle(
                color: Color(0xFF1C1C1E), fontSize: 14)),
            )),
            const SizedBox(width: 6),
            Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: child)),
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

/// 计时器左边的红点：录制中呼吸（透明度与大小一起缓变），
/// 暂停常亮，没录时暗着占位。
class _BreathingDot extends StatefulWidget {
  final bool breathing;
  final bool lit;
  const _BreathingDot({required this.breathing, required this.lit});

  @override
  State<_BreathingDot> createState() => _BreathingDotState();
}

class _BreathingDotState extends State<_BreathingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.breathing) _ctrl.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_BreathingDot old) {
    super.didUpdateWidget(old);
    if (widget.breathing && !_ctrl.isAnimating) {
      _ctrl.repeat(reverse: true);
    } else if (!widget.breathing && _ctrl.isAnimating) {
      _ctrl.stop();
      _ctrl.value = 1;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_ctrl.value);
        final opacity = widget.breathing
            ? 0.35 + 0.65 * t
            : widget.lit
                ? 1.0
                : 0.35;
        final size = widget.breathing ? 8.0 + 3.0 * t : 10.0;
        return Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFFE53935).withValues(alpha: opacity),
          ),
        );
      },
    );
  }
}

/// Six vertical capsules, illuminated left to right by microphone level.
class _LevelMeter extends StatelessWidget {
  final double level;
  const _LevelMeter({required this.level});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    textDirection: TextDirection.ltr,
    children: List.generate(6, (i) {
      final strength = (level * 6 - i).clamp(0.0, 1.0);
      return AnimatedContainer(
        key: ValueKey('meter-bar-$i'),
        duration: const Duration(milliseconds: 100),
        width: 5, height: 16,
        margin: EdgeInsets.only(right: i == 5 ? 0 : 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(3),
          color: AppColors.accent.withValues(alpha: .27 + .73 * strength),
        ),
      );
    }),
  );
}

class _SilverEdge extends CustomPainter {
  const _SilverEdge();

  @override
  void paint(Canvas canvas, Size size) {
    const edgeWidth = 0.6;
    final rect = (Offset.zero & size).deflate(edgeWidth / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = edgeWidth
      ..shader = const LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [Color(0xC0FFFFFF), Color(0x70FFFFFF), Color(0x40FFFFFF)],
        stops: [0, .32, 1],
      ).createShader(rect);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)), paint);
  }

  @override
  bool shouldRepaint(_SilverEdge oldDelegate) => false;
}

/// 按钮银边：CustomPaint 直接包住按钮，画布尺寸就是按钮尺寸，
/// 边线正好贴按钮边缘。（不能用 foregroundBuilder：它只拿到内容
/// 尺寸，边线会缩到图标外框；也不能用 Stack 叠加：按钮会在
/// Stack 里缩到内容大小、图标跑到左上角。）
class _Rimmed extends StatelessWidget {
  final Widget child;
  const _Rimmed({required this.child});

  @override
  Widget build(BuildContext context) =>
      CustomPaint(foregroundPainter: const _SilverEdge(), child: child);
}
