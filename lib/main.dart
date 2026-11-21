import 'dart:ui';

import 'package:flutter/material.dart';

import 'camera/camera_preview.dart';
import 'coordinator/selfie_prompt_controller.dart';
import 'prompt/prompt_text_view.dart';

/// 示例提示词（接入真实业务时由上层传入）。
const String _demoPrompt =
    '大家好，欢迎来到我的自拍介绍。\n'
    '今天想和你聊聊我最近在做的项目。\n'
    '我平时喜欢拍照、剪辑视频，也乐于尝试新的工具。\n'
    '如果你喜欢这类内容，记得点个关注。\n'
    '我们下期再见，拜拜。';

void main() => runApp(const SelfiePromptApp());

class SelfiePromptApp extends StatelessWidget {
  const SelfiePromptApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Selfie Prompt',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        scaffoldBackgroundColor: const Color(0xFF1C1C1E),
        brightness: Brightness.dark,
      ),
      home: const SelfiePromptPage(promptText: _demoPrompt),
    );
  }
}

class SelfiePromptPage extends StatefulWidget {
  final String promptText;

  const SelfiePromptPage({super.key, required this.promptText});

  @override
  State<SelfiePromptPage> createState() => _SelfiePromptPageState();
}

class _SelfiePromptPageState extends State<SelfiePromptPage> {
  late final SelfiePromptController _controller;
  late final CameraPreviewController _camera;
  final _listKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _controller = SelfiePromptController(promptText: widget.promptText);
    _camera = CameraPreviewController();
    _camera.init();
    _controller.addListener(_alignToCurrent);
    _controller.setup();
  }

  @override
  void dispose() {
    _controller.removeListener(_alignToCurrent);
    _controller.dispose();
    _camera.dispose();
    super.dispose();
  }

  void _alignToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _listKey.currentContext?.size;
      final list = PromptSentenceList(model: _controller.model);
      _controller.scroll.alignTo(
        _controller.model.currentIndex,
        lineHeight: list.lineHeight,
        viewportHeight: box?.height ?? 300,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final sheetHeight = size.height * 0.62;

    return Scaffold(
      body: Stack(
        children: [
          // 全屏前置相机预览（不可用时深色占位）。
          Positioned.fill(child: CameraPreviewWidget(controller: _camera)),

          // 顶部 0→35% 黑色渐变遮罩，保证顶部文字可读。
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

          // 顶部栏：左上句进度胶囊，右上切换镜头。
          Positioned(
            top: MediaQuery.of(context).padding.top + 12,
            left: 16,
            right: 16,
            child: Row(
              children: [
                _ProgressCapsule(controller: _controller),
                const Spacer(),
                _IconCircleButton(
                  icon: Icons.cameraswitch,
                  onTap: _camera.switchCamera,
                ),
              ],
            ),
          ),

          // 下部约 62% 高度磨砂浮层。
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: sheetHeight,
            child: _PromptSheet(
              controller: _controller,
              listKey: _listKey,
            ),
          ),
        ],
      ),
    );
  }
}

/// 左上角句进度胶囊「03/08」。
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
        color: Colors.black.withOpacity(0.4),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '$current/$total',
        style: const TextStyle(color: Colors.white, fontSize: 14),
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
          color: Colors.black.withOpacity(0.4),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }
}

/// 下部磨砂浮层：提示词列表 + 进度条 + 提示文案 + 操作按钮。
class _PromptSheet extends StatelessWidget {
  final SelfiePromptController controller;
  final GlobalKey listKey;

  const _PromptSheet({required this.controller, required this.listKey});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          color: Colors.black.withOpacity(0.6),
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
                    child: Container(
                      key: listKey,
                      child: PromptSentenceList(model: controller.model),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _ProgressBar(controller: controller),
              const SizedBox(height: 10),
              Center(
                child: Text(
                  controller.hintText,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
              const SizedBox(height: 16),
              _ActionRow(controller: controller),
            ],
          ),
        ),
      ),
    );
  }
}

/// 进度条：高 3，已完成紫色，剩余深灰。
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
        backgroundColor: const Color(0xFF2C2C2E),
        valueColor: const AlwaysStoppedAnimation(Color(0xFF7C5CFF)),
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  final SelfiePromptController controller;

  const _ActionRow({required this.controller});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _RoundButton(
          label: '重来',
          icon: Icons.refresh,
          backgroundColor: const Color(0xFF2C2C2E),
          onTap: controller.reset,
        ),
        _PrimaryButton(controller: controller),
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
            Text(label,
                style: const TextStyle(color: Colors.white, fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

/// 右侧主按钮：语音模式为紫色麦克风（录音时带紫色光晕）；降级模式为「手动下一句」。
class _PrimaryButton extends StatelessWidget {
  final SelfiePromptController controller;

  const _PrimaryButton({required this.controller});

  @override
  Widget build(BuildContext context) {
    if (controller.isFallback) {
      return GestureDetector(
        onTap: controller.primaryAction,
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: const Color(0xFF7C5CFF),
            borderRadius: BorderRadius.circular(32),
          ),
          child: Row(
            children: [
              const Icon(Icons.touch_app, color: Colors.white, size: 22),
              const SizedBox(width: 8),
              Text(controller.primaryButtonLabel,
                  style: const TextStyle(color: Colors.white, fontSize: 14)),
            ],
          ),
        ),
      );
    }

    final listening = controller.isListening;
    return GestureDetector(
      onTap: controller.primaryAction,
      child: Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: const Color(0xFF7C5CFF),
          shape: BoxShape.circle,
          boxShadow: listening
              ? [
                  BoxShadow(
                    color: const Color(0xFF7C5CFF).withOpacity(0.5),
                    blurRadius: 20,
                    spreadRadius: 4,
                  ),
                ]
              : null,
        ),
        child: Icon(
          listening ? Icons.mic_off : Icons.mic,
          color: Colors.white,
          size: 26,
        ),
      ),
    );
  }
}
