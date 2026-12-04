// 诊断日志落盘：按平台分流。
// 有 dart:io（iOS / 桌面）走真实文件；网页走空实现（只留控制台输出）。
export 'diag_file_sink_web.dart' if (dart.library.io) 'diag_file_sink_io.dart';
