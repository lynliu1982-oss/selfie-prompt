import 'dart:io';

Future<bool> localFileExists(String path) => File(path).exists();

Future<void> localFileDelete(String path) async {
  try {
    await File(path).delete();
  } catch (_) {
    // 文件已不在了也算删完。
  }
}
