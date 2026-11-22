/// 录制方向角度换算（与原生 `writerTransform(for:)` 保持同一套映射）。
/// 返回旋转角度（度），以及是否竖屏。
class OrientationMapping {
  const OrientationMapping._();

  /// 方向标签：portrait / portraitUpsideDown / landscapeLeft / landscapeRight / unknown。
  /// 与原生 connection 旋转角一致：portrait 0 / landscapeLeft 90 /
  /// portraitUpsideDown 180 / landscapeRight 270。
  static int angleDegrees(String orientation) {
    switch (orientation) {
      case 'portrait':
        return 0;
      case 'portraitUpsideDown':
        return 180;
      case 'landscapeLeft':
        return 90;
      case 'landscapeRight':
        return 270;
      default:
        return 0;
    }
  }

  static bool isPortrait(String orientation) {
    return orientation == 'portrait' || orientation == 'portraitUpsideDown';
  }
}
