import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// 摄像头预览控制器：持有 [CameraController]，支持前后镜头切换。
///
/// 基于 camera 插件：iOS 底层走 AVFoundation，Android 走 CameraX。
/// 相机权限由插件在 initialize 时申请；拒绝或失败时 [error] 非空，
/// 界面用深色占位背景兜底，保证完整交互可跑通。
class CameraPreviewController extends ChangeNotifier {
  CameraController? controller;
  String? error;

  List<CameraDescription> _cameras = const [];
  int _selected = 0;
  bool _mirror = true;

  bool get isInitialized => controller?.value.isInitialized ?? false;
  bool get mirror => _mirror;

  Future<void> init() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        error = '未检测到可用摄像头';
        notifyListeners();
        return;
      }
      final front = _cameras.indexWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
      );
      _selected = front >= 0 ? front : 0;
      await _apply(_cameras[_selected]);
    } catch (e) {
      error = e.toString();
      notifyListeners();
    }
  }

  /// 切换前后镜头。
  Future<void> switchCamera() async {
    if (_cameras.length < 2) return;
    _selected = (_selected + 1) % _cameras.length;
    await _apply(_cameras[_selected]);
  }

  Future<void> _apply(CameraDescription description) async {
    final old = controller;
    controller = CameraController(
      description,
      ResolutionPreset.medium,
      enableAudio: false,
    );
    await controller!.initialize();
    await old?.dispose();
    _mirror = description.lensDirection == CameraLensDirection.front;
    notifyListeners();
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }
}

/// 前置摄像头自拍预览（前置镜头自动镜像）。
class CameraPreviewWidget extends StatelessWidget {
  final CameraPreviewController controller;

  const CameraPreviewWidget({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.error != null) {
          return const _Placeholder(label: '相机预览不可用');
        }
        if (!controller.isInitialized) {
          return const _Placeholder(label: '正在开启摄像头…');
        }
        Widget preview = CameraPreview(controller.controller!);
        if (controller.mirror) {
          preview = Transform(
            transform: Matrix4.identity()..scale(-1.0, 1.0, 1.0),
            alignment: Alignment.center,
            child: preview,
          );
        }
        return SizedBox.expand(child: preview);
      },
    );
  }
}

class _Placeholder extends StatelessWidget {
  final String label;

  const _Placeholder({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF1C1C1E),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.camera_alt_outlined, color: Colors.white24, size: 48),
          const SizedBox(height: 12),
          Text(label, style: const TextStyle(color: Colors.white38, fontSize: 12)),
        ],
      ),
    );
  }
}
