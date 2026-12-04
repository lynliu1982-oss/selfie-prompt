// 网页预览：浏览器没有应用沙盒文件，任何路径都当作不存在，删除为空操作。
// 因此 SavedRecordings.load() 在网页上会剪掉所有旧条目——符合预期，
// 网页预览不产生真实录制文件。
Future<bool> localFileExists(String path) async => false;

Future<void> localFileDelete(String path) async {}
