/// 诊断日志落盘（网页预览）：浏览器没有应用沙盒，不落盘；
/// 只走控制台（DiagLog 里已有 debugPrint）。
class DiagFileSink {
  Future<void> append(String line) async {}
}
