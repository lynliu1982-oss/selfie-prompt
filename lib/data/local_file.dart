// 本地文件存在性 / 删除：按平台分流。
// 有 dart:io（iOS / 桌面）走真实文件；网页没有本地文件，恒返回不存在、删除为空操作。
export 'local_file_web.dart' if (dart.library.io) 'local_file_io.dart';
