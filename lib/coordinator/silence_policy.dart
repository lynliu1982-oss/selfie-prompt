/// 识别静默提示阈值。8 秒是原有的轻声提示；20 秒仍无任何 partial 判定为未识别到内容。
class SilencePolicy {
  const SilencePolicy._();

  static const int silentHintSeconds = 8;
  static const int silentTooLongSeconds = 20;
}
